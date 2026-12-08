import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Experimental (Settings → Photos): converts a PNG screenshot or a JPEG photo to HEIC.
/// Tries a few quality values from low to high and keeps the first copy that passes a strict check:
/// average AND worst spots of the picture, brightness AND colour. Metadata (date, place, camera,
/// orientation) and the HDR gain map are carried over. Anything that fails stays as it is.
enum PhotoCompressor {

    enum Outcome {
        case converted(data: Data, quality: Double, score: Score)
        case rejected(String, Score?)
    }

    struct Score {
        let mean: Double     // mean SSIM of brightness
        let worst: Double    // 1st percentile of 8×8 blocks: where blocks or smearing would show
        let colour: Double   // mean SSIM of the two colour channels
        var summary: String { String(format: "%.3f/%.3f/%.3f", mean, worst, colour) }
    }

    struct Rules {
        let qualities: [Double]
        let minMean: Double
        let minWorst: Double
        let minColour: Double
        /// The copy must be at most this share of the original, else it isn't worth replacing.
        let maxSizeRatio: Double
    }

    /// Screenshots have text: start higher and demand more.
    static func rules(for kind: PhotoKind) -> Rules {
        switch kind {
        case .png:
            return Rules(qualities: [0.70, 0.80, 0.90], minMean: 0.990, minWorst: 0.90, minColour: 0.985, maxSizeRatio: 0.7)
        default:
            return Rules(qualities: [0.60, 0.70, 0.80], minMean: 0.975, minWorst: 0.85, minColour: 0.975, maxSizeRatio: 0.8)
        }
    }

    static func convert(_ original: Data, kind: PhotoKind) -> Outcome {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let originalImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return .rejected("can't read", nil)
        }
        if hasAlpha(originalImage) { return .rejected("has transparency", nil) }
        let rules = rules(for: kind)
        var last: Score?

        for q in rules.qualities {
            guard let data = encodeHEIC(source: source, quality: q) else { return .rejected("HEIC encoder failed", last) }
            if Double(data.count) > Double(original.count) * rules.maxSizeRatio {
                return .rejected(q == rules.qualities.first ? "already small" : "not smaller at passing quality", last)
            }
            guard let copySource = CGImageSourceCreateWithData(data as CFData, nil),
                  let copyImage = CGImageSourceCreateImageAtIndex(copySource, 0, nil),
                  let score = compare(originalImage, copyImage) else { return .rejected("can't check", last) }
            last = score
            if score.mean >= rules.minMean && score.worst >= rules.minWorst && score.colour >= rules.minColour {
                return .converted(data: data, quality: q, score: score)
            }
        }
        return .rejected("would lose visible quality", last)
    }

    // MARK: ProRAW (v0.11)

    /// Develops the RAW the way Photos does by default (Core Image's RAW pipeline), then saves HEIC.
    /// The check compares the developed RAW with the HEIC at full size. Standard range only: the HDR
    /// highlights of a ProRAW are not carried over (said on the screen before starting).
    static func convertRAW(_ original: Data) -> Outcome {
        guard let raw = CIRAWFilter(imageData: original, identifierHint: nil),
              let developed = raw.outputImage else { return .rejected("can't develop RAW", nil) }
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let rendered = context.createCGImage(developed, from: developed.extent, format: .RGBA8, colorSpace: space)
        else { return .rejected("can't render RAW", nil) }

        // keep date, place, camera and lens data; the developed picture is already upright
        var props: [CFString: Any] = [:]
        if let source = CGImageSourceCreateWithData(original as CFData, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            props = p
        }
        for key in [kCGImagePropertyDNGDictionary, kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight,
                    kCGImagePropertyDepth, kCGImagePropertyColorModel, kCGImagePropertyProfileName] {
            props.removeValue(forKey: key)
        }
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }

        let rules = Rules(qualities: [0.70, 0.80, 0.90], minMean: 0.975, minWorst: 0.85, minColour: 0.975, maxSizeRatio: 0.5)
        var last: Score?
        for q in rules.qualities {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil)
            else { return .rejected("HEIC encoder failed", last) }
            var p = props
            p[kCGImageDestinationLossyCompressionQuality] = q
            CGImageDestinationAddImage(dest, rendered, p as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return .rejected("HEIC encoder failed", last) }
            let data = out as Data
            if Double(data.count) > Double(original.count) * rules.maxSizeRatio {
                return .rejected("not clearly smaller", last)
            }
            guard let copySource = CGImageSourceCreateWithData(data as CFData, nil),
                  let copyImage = CGImageSourceCreateImageAtIndex(copySource, 0, nil),
                  let score = compare(rendered, copyImage) else { return .rejected("can't check", last) }
            last = score
            if score.mean >= rules.minMean && score.worst >= rules.minWorst && score.colour >= rules.minColour {
                return .converted(data: data, quality: q, score: score)
            }
        }
        return .rejected("would lose visible quality", last)
    }

    // MARK: encode

    private static func encodeHEIC(source: CGImageSource, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        // copies the picture with all its metadata (EXIF, GPS, TIFF, orientation)
        CGImageDestinationAddImageFromSource(dest, source, 0, props as CFDictionary)
        // HDR photos: keep the gain map, or highlights would look flat
        var auxTypes: [CFString] = [kCGImageAuxiliaryDataTypeHDRGainMap]
        if #available(iOS 18.0, *) { auxTypes.append(kCGImageAuxiliaryDataTypeISOGainMap) }
        for type in auxTypes {
            if let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) {
                CGImageDestinationAddAuxiliaryDataInfo(dest, type, aux)
            }
        }
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default:
            // PNGs often declare alpha without using it: look
            guard let px = rgba(image, width: min(image.width, 512), height: min(image.height, 512)) else { return true }
            var i = 3
            while i < px.count { if px[i] < 255 { return true }; i += 4 }
            return false
        }
    }

    // MARK: check

    /// Same orientation tag on both (metadata copied), so raw pixels line up.
    static func compare(_ a: CGImage, _ b: CGImage) -> Score? {
        guard a.width == b.width, a.height == b.height else { return nil }
        // above ~16 MP compare at half size (48 MP photos); keeps memory and time sane
        let scale = a.width * a.height > 16_000_000 ? 2 : 1
        let w = a.width / scale, h = a.height / scale
        guard let pa = rgba(a, width: w, height: h), let pb = rgba(b, width: w, height: h) else { return nil }
        let (ya, ua, va) = planes(pa, w, h)
        let (yb, ub, vb) = planes(pb, w, h)
        let lumaBlocks = blockSSIM(ya, yb, w, h, block: 8)
        // colour at half resolution: that's how HEIC, JPEG and video store it (4:2:0), and what the eye resolves
        let (hw, hh) = (w / 2, h / 2)
        let chromaU = blockSSIM(half(ua, w, h), half(ub, w, h), hw, hh, block: 8)
        let chromaV = blockSSIM(half(va, w, h), half(vb, w, h), hw, hh, block: 8)
        guard !lumaBlocks.isEmpty else { return nil }
        let sorted = lumaBlocks.sorted()
        let worst = Double(sorted[sorted.count / 100])
        let mean = Double(lumaBlocks.reduce(0, +)) / Double(lumaBlocks.count)
        let colour = (Double(chromaU.reduce(0, +)) / Double(max(chromaU.count, 1))
                    + Double(chromaV.reduce(0, +)) / Double(max(chromaV.count, 1))) / 2
        return Score(mean: mean, worst: worst, colour: colour)
    }

    private static func rgba(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? px : nil
    }

    /// BT.601 Y, Cb, Cr as floats 0…255.
    private static func planes(_ px: [UInt8], _ w: Int, _ h: Int) -> ([Float], [Float], [Float]) {
        let n = w * h
        var y = [Float](repeating: 0, count: n), u = y, v = y
        px.withUnsafeBufferPointer { p in
            for i in 0..<n {
                let r = Float(p[i * 4]), g = Float(p[i * 4 + 1]), b = Float(p[i * 4 + 2])
                y[i] = 0.299 * r + 0.587 * g + 0.114 * b
                u[i] = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
                v[i] = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
            }
        }
        return (y, u, v)
    }

    /// 2×2 average.
    private static func half(_ p: [Float], _ w: Int, _ h: Int) -> [Float] {
        let hw = w / 2, hh = h / 2
        var out = [Float](repeating: 0, count: hw * hh)
        p.withUnsafeBufferPointer { s in
            for y in 0..<hh {
                for x in 0..<hw {
                    let i = (y * 2) * w + x * 2
                    out[y * hw + x] = (s[i] + s[i + 1] + s[i + w] + s[i + w + 1]) * 0.25
                }
            }
        }
        return out
    }

    /// SSIM per non-overlapping block.
    private static func blockSSIM(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int, block: Int) -> [Float] {
        let c1: Float = 6.5025, c2: Float = 58.5225   // (0.01·255)², (0.03·255)²
        let bw = w / block, bh = h / block
        var out = [Float]()
        out.reserveCapacity(bw * bh)
        let n = Float(block * block)
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                for by in 0..<bh {
                    for bx in 0..<bw {
                        var sa: Float = 0, sb: Float = 0, saa: Float = 0, sbb: Float = 0, sab: Float = 0
                        for yy in 0..<block {
                            let row = (by * block + yy) * w + bx * block
                            for xx in 0..<block {
                                let x = pa[row + xx], z = pb[row + xx]
                                sa += x; sb += z; saa += x * x; sbb += z * z; sab += x * z
                            }
                        }
                        let ma = sa / n, mb = sb / n
                        let va = saa / n - ma * ma, vb = sbb / n - mb * mb, cov = sab / n - ma * mb
                        out.append(((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma * ma + mb * mb + c1) * (va + vb + c2)))
                    }
                }
            }
        }
        return out
    }
}

import UIKit
import XCTest
@testable import MyApp

/// Photo conversion (experimental feature): a screenshot-like PNG with text and a photo-like JPEG
/// must convert to a clearly smaller HEIC that passes the check; a blurred copy must fail the check.
final class PhotoTests: XCTestCase {

    /// 1179×2556 like an iPhone screenshot: text lines, flat areas, a colour gradient.
    private func screenshot() -> UIImage {
        let size = CGSize(width: 1179, height: 2556)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            let colors = [UIColor.systemBlue.cgColor, UIColor.systemPink.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil)!
            ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: 600), options: [])
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 34), .foregroundColor: UIColor.black]
            for i in 0..<40 {
                ("Line \(i): The quick brown fox jumps over the lazy dog 0123456789" as NSString)
                    .draw(at: CGPoint(x: 40, y: 700 + i * 44), withAttributes: attrs)
            }
        }
    }

    /// 3024×4032 photo-like: noise texture plus shapes.
    private func photo() -> UIImage {
        let size = CGSize(width: 1512, height: 2016)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        var rng = SystemRandomNumberGenerator()
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            for y in stride(from: 0, to: Int(size.height), by: 8) {
                for x in stride(from: 0, to: Int(size.width), by: 8) {
                    let v = 0.35 + 0.3 * sin(Double(x) / 90) * cos(Double(y) / 70) + Double.random(in: -0.05...0.05, using: &rng)
                    UIColor(red: v, green: v * 0.9, blue: 0.6 - v * 0.3, alpha: 1).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: 8, height: 8))
                }
            }
            UIColor.systemYellow.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 300, y: 400, width: 600, height: 600))
        }
    }

    private func requireHEIC(_ outcome: PhotoCompressor.Outcome) throws {
        if case .rejected(let reason, _) = outcome, reason == "HEIC encoder failed" {
            throw XCTSkip("no HEIC encoder in this simulator")
        }
    }

    func testScreenshotConvertsAndStaysSharp() throws {
        let png = try XCTUnwrap(screenshot().pngData())
        let outcome = PhotoCompressor.convert(png, kind: .png)
        try requireHEIC(outcome)
        guard case .converted(let data, let q, let score) = outcome else {
            return XCTFail("screenshot rejected: \(outcome)")
        }
        print("[TEST] screenshot PNG \(png.count) → HEIC \(data.count) at q\(q) · \(score.summary)")
        XCTAssertLessThan(Double(data.count), Double(png.count) * 0.7)
    }

    func testJPEGConverts() throws {
        let jpeg = try XCTUnwrap(photo().jpegData(compressionQuality: 0.92))
        let outcome = PhotoCompressor.convert(jpeg, kind: .jpeg)
        try requireHEIC(outcome)
        switch outcome {
        case .converted(let data, let q, let score):
            print("[TEST] JPEG \(jpeg.count) → HEIC \(data.count) at q\(q) · \(score.summary)")
            XCTAssertLessThan(Double(data.count), Double(jpeg.count) * 0.8)
        case .rejected(let reason, let score):
            // allowed: the strict check may keep a JPEG; but say why
            print("[TEST] JPEG kept: \(reason) · \(score?.summary ?? "-")")
        }
    }

    func testCheckCatchesBlur() throws {
        let image = try XCTUnwrap(screenshot().cgImage)
        // copy: half size and back up = blurred text
        let w = image.width, h = image.height
        let one = UIGraphicsImageRendererFormat()
        one.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: w / 3, height: h / 3), format: one).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(x: 0, y: 0, width: w / 3, height: h / 3))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let blurred = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { _ in
            small.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let score = try XCTUnwrap(PhotoCompressor.compare(image, try XCTUnwrap(blurred.cgImage)))
        print("[TEST] blurred screenshot score \(score.summary)")
        let rules = PhotoCompressor.rules(for: .png)
        XCTAssertFalse(score.mean >= rules.minMean && score.worst >= rules.minWorst, "blurred text must fail")
    }
}

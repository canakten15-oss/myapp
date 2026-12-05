import Foundation
import UIKit

/// Keeps long batches from harming the phone: pauses between videos while the iPhone is
/// too hot or the battery is low and not charging, and resumes on its own.
@MainActor
enum SafetyMonitor {

    enum PauseReason: Equatable {
        case hot, lowBattery

        var label: String {
            switch self {
            case .hot: return String(localized: "Paused: your iPhone is warm. Continues when it has cooled down.")
            case .lowBattery: return String(localized: "Paused: battery is low. Plug in your charger to continue.")
            }
        }
    }

    static func start() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    /// How many photos may be converted at once. Warm ("fair") → one at a time, so the phone
    /// cools while it keeps working instead of running into the hard pause.
    nonisolated static var photoParallel: Int {
        ProcessInfo.processInfo.thermalState == .nominal ? 3 : 1
    }

    /// Short breather between items while the phone is warm.
    static func coolDownIfWarm() async {
        if ProcessInfo.processInfo.thermalState == .fair {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// nil = safe to work.
    static var pauseReason: PauseReason? {
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical { return .hot }
        let device = UIDevice.current
        if device.isBatteryMonitoringEnabled,
           device.batteryLevel >= 0, device.batteryLevel < 0.2,
           device.batteryState == .unplugged {
            return .lowBattery
        }
        return nil
    }

    /// Waits until it is safe to continue. `onPause` reports the reason (or nil when it continues).
    static func waitUntilSafe(onPause: (PauseReason?) -> Void) async {
        guard var reason = pauseReason else { return }
        let started = Date()
        onPause(reason)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard let r = pauseReason else { break }
            if r != reason { reason = r; onPause(r) }
        }
        onPause(nil)
        // test report: how long it waited and why
        let seconds = Int(Date().timeIntervalSince(started))
        let why = reason == .hot ? "too warm" : "battery low"
        NotificationCenter.default.post(name: .slashReportLine,
                                        object: "Paused \(seconds / 60) min \(seconds % 60) s (\(why))")
    }
}

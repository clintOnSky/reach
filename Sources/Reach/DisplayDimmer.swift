import AppKit
import CoreGraphics

/// While the phone uses only its own phone-shaped display, the Mac's real screens go dark, like a closed laptop.
/// They light up again when someone uses the Mac itself, when the phone display turns off, or when the phone leaves.
final class DisplayDimmer {
    static let shared = DisplayDimmer()

    /// Called (on main) when someone at the Mac brought the screens back.
    var onLocalUse: (() -> Void)?
    private(set) var isDimmed = false
    private var dimmedIDs: [CGDirectDisplayID] = []
    private var watch: Timer?
    private let savedKey = "dimmer.savedBrightness" // display id -> brightness, kept in case Reach quits while dim

    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanFn = @convention(c) (CGDirectDisplayID) -> Bool
    private let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private lazy var getBrightness: GetFn? = sym("DisplayServicesGetBrightness")
    private lazy var setBrightness: SetFn? = sym("DisplayServicesSetBrightness")
    private lazy var canChange: CanFn? = sym("DisplayServicesCanChangeBrightness")

    private func sym<T>(_ name: String) -> T? {
        guard let ds, let p = dlsym(ds, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    /// Puts back brightness saved by a run that ended while the screens were dark.
    func restoreAfterCrash() {
        guard let saved = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: Float], !saved.isEmpty else { return }
        for (id, value) in saved { if let n = UInt32(id) { _ = setBrightness?(n, value) } }
        UserDefaults.standard.removeObject(forKey: savedKey)
    }

    func dim(except keep: CGDirectDisplayID) {
        guard !isDimmed else { return }
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        var saved: [String: Float] = [:]
        dimmedIDs = []
        for id in ids.prefix(Int(count)) where id != keep && CGDisplayIsActive(id) != 0 {
            var b: Float = 0
            if canChange?(id) == true, getBrightness?(id, &b) == 0 {
                saved[String(id)] = b
                _ = setBrightness?(id, 0)
            }
            // Brightness alone leaves a faint picture (and most external screens can't change it): fade to black too.
            CGSetDisplayTransferByFormula(id, 0, 0, 1, 0, 0, 1, 0, 0, 1)
            dimmedIDs.append(id)
        }
        guard !dimmedIDs.isEmpty else { return }
        UserDefaults.standard.set(saved, forKey: savedKey)
        isDimmed = true
        log("dimmed \(dimmedIDs.count) display(s)")
        let since = Date()
        watch = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.checkLocalUse(since: since) }
    }

    func restore() {
        guard isDimmed else { return }
        watch?.invalidate(); watch = nil
        CGDisplayRestoreColorSyncSettings()
        restoreAfterCrash()
        dimmedIDs = []
        isDimmed = false
        log("screens restored")
    }

    /// Input newer than Reach's own last event (by a margin) came from a real keyboard, mouse or trackpad.
    private func checkLocalUse(since: Date) {
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        let lastEvent = Date().addingTimeInterval(-idle)
        let ours = max(Input.shared.lastPost.value, since)
        guard lastEvent.timeIntervalSince(ours) > 0.25 else { return }
        restore()
        onLocalUse?()
    }
}

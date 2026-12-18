import AppKit
import CVirtualDisplay

/// An extra display shaped like the phone's screen. macOS treats it as a real monitor, so windows can be
/// dragged onto it and the phone shows it at full size instead of a shrunken laptop screen.
final class VirtualDisplay {
    static let shared = VirtualDisplay()
    private var display: CGVirtualDisplay?
    private(set) var displayID: CGDirectDisplayID?
    private(set) var size = CGSize.zero

    var isOn: Bool { display != nil }

    /// width/height are in points (the phone's CSS pixels); the display runs at 2x (HiDPI).
    @discardableResult
    func create(width: Int, height: Int) -> CGDirectDisplayID? {
        let w = max(640, min(width, 2560)) & ~1
        let h = max(640, min(height, 2560)) & ~1
        if let id = displayID, Int(size.width) == w, Int(size.height) == h { return id }
        destroy()

        let desc = CGVirtualDisplayDescriptor()
        desc.queue = DispatchQueue.main
        desc.name = "Reach Phone Display"
        desc.maxPixelsWide = UInt32(w * 2)
        desc.maxPixelsHigh = UInt32(h * 2)
        // About 160 points per inch, so text comes out phone-sized.
        desc.sizeInMillimeters = CGSize(width: Double(w) / 160 * 25.4, height: Double(h) / 160 * 25.4)
        desc.productID = 0x5245
        desc.vendorID = 0x5243
        desc.serialNum = 0x0001
        desc.terminationHandler = { [weak self] _, _ in
            DispatchQueue.main.async { self?.display = nil; self?.displayID = nil }
        }
        let vd = CGVirtualDisplay(descriptor: desc)
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [CGVirtualDisplayMode(width: UInt(w), height: UInt(h), refreshRate: 60)]
        guard vd.apply(settings), vd.displayID != 0 else {
            log("virtual display: applySettings failed")
            return nil
        }
        display = vd
        displayID = vd.displayID
        size = CGSize(width: w, height: h)
        log("virtual display \(vd.displayID) \(w)x\(h)")
        return vd.displayID
    }

    func destroy() {
        display = nil   // releasing the object removes the display
        displayID = nil
        size = .zero
    }
}

import AppKit
import ScreenCaptureKit

/// Takes a picture of one screen itself, so nothing waits for a drag on the Mac, and saves it where macOS saves
/// screenshots.
enum Screenshot {
    struct Failure: Error {}

    /// A full-resolution PNG of the display, without the pointer.
    static func take(display: CGDirectDisplayID) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = content.displays.first(where: { $0.displayID == display }) ?? content.displays.first else { throw Failure() }
        let cfg = SCStreamConfiguration()
        let mode = CGDisplayCopyDisplayMode(d.displayID)
        cfg.width = mode?.pixelWidth ?? d.width * 2
        cfg.height = mode?.pixelHeight ?? d.height * 2
        cfg.showsCursor = false
        cfg.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []),
                                                               configuration: cfg)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw Failure() }
        return png
    }

    /// The folder chosen in the Screenshot app's Options menu, or the Desktop.
    static var folder: URL {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        guard let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") else { return desktop }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue ? url : desktop
    }

    /// File name in the style macOS uses: "Screenshot 2026-12-18 at 14.05.33.png".
    static func name(at date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: date)).png"
    }

    /// Writes the PNG into the screenshot folder without replacing a file already there.
    static func save(_ png: Data, name: String) throws -> URL {
        let dir = folder
        let base = (name as NSString).deletingPathExtension
        var url = dir.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(base) \(n).png"); n += 1 }
        try png.write(to: url, options: .withoutOverwriting)
        return url
    }
}

import AppKit

/// Watches the Mac clipboard and tells the phone when it changes; puts the phone's clipboard onto the Mac.
/// Passwords copied from password managers (marked concealed) are never sent.
final class Clipboard {
    static let shared = Clipboard()
    enum Item { case text(String), image(Data) }

    var onChange: ((Item) -> Void)?
    private var lastCount = NSPasteboard.general.changeCount
    private var timer: Timer?
    private static let maxImage = 2 * 1024 * 1024

    func start() {
        guard timer == nil else { return }
        lastCount = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in self?.poll() }
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// Since macOS 15.4 an app reading the clipboard on its own shows a "paste from other apps" alert on the
    /// Mac, which nobody at the phone can answer. Reach reads the Mac's clipboard only once the user has set
    /// Reach to "Allow" under System Settings › Privacy & Security › Paste from Other Apps.
    static var canRead: Bool {
        if #available(macOS 15.4, *) { return NSPasteboard.general.accessBehavior == .alwaysAllow }
        return true
    }

    /// Asked from the menu, with the user at the Mac: reading once makes macOS ask, and its alert offers
    /// "Always Allow". Afterwards, or if it was refused before, opens the setting.
    static func requestAccess() {
        _ = NSPasteboard.general.string(forType: .string)
        if !canRead {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard")!)
        }
    }

    /// Call after Reach itself writes to the clipboard, so it isn't echoed back to the phone.
    func ignoreCurrentChange() { lastCount = NSPasteboard.general.changeCount }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        guard Settings.shared.shareClipboard, Self.canRead, let item = current() else { return }
        onChange?(item)
    }

    func current() -> Item? {
        let pb = NSPasteboard.general
        let types = pb.types ?? []
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        if types.contains(concealed) || types.contains(transient) { return nil }
        // A copied file in Finder carries its icon as an image; send the name instead.
        if types.contains(.fileURL) {
            if let url = pb.readObjects(forClasses: [NSURL.self])?.first as? URL,
               ["png", "jpg", "jpeg", "heic", "gif", "tiff"].contains(url.pathExtension.lowercased()),
               let img = NSImage(contentsOf: url), let png = Self.png(img) {
                return .image(png)
            }
            if let s = pb.string(forType: .string) { return .text(s) }
            return nil
        }
        if let s = pb.string(forType: .string), !s.isEmpty { return .text(String(s.prefix(200_000))) }
        if types.contains(.png) || types.contains(.tiff), let img = NSImage(pasteboard: pb), let png = Self.png(img) {
            return .image(png)
        }
        return nil
    }

    func setText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        ignoreCurrentChange()
    }

    func setImage(_ data: Data) {
        guard let img = NSImage(data: data) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
        ignoreCurrentChange()
    }

    /// PNG, scaled down until it fits under 2 MB.
    static func png(_ img: NSImage) -> Data? {
        guard var cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        for _ in 0..<5 {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let data = rep.representation(using: .png, properties: [:]), data.count <= maxImage { return data }
            let w = cg.width * 7 / 10, h = cg.height * 7 / 10
            guard w > 16, h > 16, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let scaled = ctx.makeImage() else { return nil }
            cg = scaled
        }
        return nil
    }
}

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import IOKit.pwr_mgt

/// Things the phone can ask the Mac to do besides pointing and typing.
enum MacActions {
    // MARK: Lock, sleep, wake

    static var isLocked: Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? ((dict["CGSSessionScreenIsLocked"] as? Int) == 1)
    }

    static func lock() {
        // login.framework's SACLockScreenImmediate locks without needing a shortcut; fall back to ⌃⌘Q.
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            typealias Fn = @convention(c) () -> Int32
            _ = unsafeBitCast(sym, to: Fn.self)()
            return
        }
        Input.shared.queue.async { Input.shared.key(CGKeyCode(kVK_ANSI_Q), mods: ["ctrl", "cmd"]) }
    }

    static func sleep() { run("/usr/bin/pmset", ["sleepnow"]) }
    static func displaySleep() { run("/usr/bin/pmset", ["displaysleepnow"]) }

    /// Wakes the display (as if someone touched the mouse) so there's a picture to send.
    static func wakeDisplay() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Reach: a device is connected" as CFString, kIOPMUserActiveLocal, &id)
        Input.shared.lastPost.value = Date() // counts as Reach's own activity, not someone at the Mac
    }

    private static var displayAssertion: IOPMAssertionID = 0
    private static var systemAssertion: IOPMAssertionID = 0

    /// While a phone is watching, keep the display on; while sharing (if chosen), keep the Mac from idle sleep.
    static func setKeepDisplayAwake(_ on: Bool) {
        setAssertion(&displayAssertion, on: on, type: kIOPMAssertPreventUserIdleDisplaySleep as CFString, reason: "Reach: a device is viewing this Mac")
    }

    static func setKeepSystemAwake(_ on: Bool) {
        setAssertion(&systemAssertion, on: on, type: kIOPMAssertPreventUserIdleSystemSleep as CFString, reason: "Reach: sharing is on")
    }

    private static func setAssertion(_ id: inout IOPMAssertionID, on: Bool, type: CFString, reason: String) {
        if on, id == 0 {
            IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        } else if !on, id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }

    enum UnlockResult: String { case ok, notLocked = "not-locked", noPassword = "no-password", untypeable, noAccess = "no-access" }

    /// Types the saved password into the lock screen and presses Return.
    static func unlock(completion: @escaping (UnlockResult) -> Void) {
        guard isLocked else { completion(.notLocked); return }
        guard let password = MacPassword.read() else { completion(.noPassword); return }
        guard Input.trusted else { completion(.noAccess); return }
        if password.contains(where: { KeyLayout.shared.lookup(String($0)) == nil }) { completion(.untypeable); return }
        wakeDisplay()
        let input = Input.shared
        input.queue.async {
            input.moveBy(dx: 1, dy: 0)
            usleep(700_000)
            // Clear anything already in the field, then type and submit.
            input.key(CGKeyCode(kVK_ANSI_A), mods: ["cmd"])
            input.key(CGKeyCode(kVK_Delete))
            usleep(50_000)
            for ch in password {
                guard let k = KeyLayout.shared.lookup(String(ch)) else { continue }
                var mods: [String] = []
                if k.shift { mods.append("shift") }
                if k.option { mods.append("opt") }
                input.key(k.code, mods: mods)
                usleep(8_000)
            }
            input.key(CGKeyCode(kVK_Return))
            DispatchQueue.main.async { completion(.ok) }
        }
    }

    // MARK: System shortcuts

    static func system(_ name: String) {
        let input = Input.shared
        input.queue.async {
            switch name {
            // Mission Control, App Exposé and the desktop come from macOS's Mission Control app, which works
            // whatever the keyboard shortcuts are; the shortcut is only the fallback.
            case "mission": if !missionControl(nil) { input.chord(CGKeyCode(kVK_UpArrow), mods: ["ctrl"]) }
            case "appwindows": if !missionControl("2") { input.chord(CGKeyCode(kVK_DownArrow), mods: ["ctrl"]) }
            case "spaceleft": input.chord(CGKeyCode(kVK_LeftArrow), mods: ["ctrl"])
            case "spaceright": input.chord(CGKeyCode(kVK_RightArrow), mods: ["ctrl"])
            case "spotlight": input.key(CGKeyCode(kVK_Space), mods: ["cmd"])
            case "desktop": if !missionControl("1") { input.chord(CGKeyCode(kVK_F11), mods: ["fn"]) }
            case "forcequit": input.key(CGKeyCode(kVK_Escape), mods: ["opt", "cmd"])
            case "back", "forward": navigate(forward: name == "forward")
            case "launchpad": DispatchQueue.main.async { _ = open(bundleID: "com.apple.apps.launcher") ?? open(bundleID: "com.apple.launchpad.launcher") }
            case "release": input.releaseAllKeys()
            default: break
            }
        }
    }

    /// Runs macOS's Mission Control app: no argument opens Mission Control, "2" shows the front app's windows,
    /// "1" shows the desktop. Running it again while it's showing puts things back.
    private static func missionControl(_ arg: String?) -> Bool {
        let exe = URL(fileURLWithPath: "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else { return false }
        do { _ = try Process.run(exe, arguments: arg.map { [$0] } ?? []); log("opened Mission Control", arg ?? ""); return true } catch { log("mission control:", error.localizedDescription); return false }
    }

    /// Apps that go back and forward with ⌘[ and ⌘] (as a trackpad swipe does), where those keys don't edit text.
    private static let bracketNavApps: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.apple.finder", "com.apple.systempreferences",
        "com.apple.AppStore", "com.apple.Music", "com.apple.TV", "com.apple.podcasts", "com.apple.iBooksX", "com.apple.helpviewer",
    ]

    /// Back or forward, like swiping between pages on the trackpad. Apple's apps take ⌘[ / ⌘]; other apps
    /// (Chrome, Brave, Firefox, Edge, Arc, VS Code…) take a mouse's back and forward buttons, which do nothing
    /// where they mean nothing, so a text editor never gets an indent.
    private static func navigate(forward: Bool) {
        let input = Input.shared
        let front = frontApp?.bundleIdentifier ?? ""
        log(forward ? "forward" : "back", "in", front, bracketNavApps.contains(front) ? "with ⌘] / ⌘[" : "with the mouse side button")
        if bracketNavApps.contains(front) {
            input.key(CGKeyCode(forward ? kVK_ANSI_RightBracket : kVK_ANSI_LeftBracket), mods: ["cmd"])
        } else {
            input.sideButton(forward ? 4 : 3)
        }
    }

    /// What the Mac's trackpad gestures do, from System Settings › Trackpad, so the phone's three- and
    /// four-finger gestures do the same things. Missing keys mean macOS's defaults.
    static func trackpadGestures() -> [String: Any] {
        func pad(_ k: String) -> Int? {
            for d in ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
                if let n = CFPreferencesCopyAppValue(k as CFString, d as CFString) as? Int { return n }
            }
            return nil
        }
        func dock(_ k: String, _ dflt: Bool) -> Bool { (CFPreferencesCopyAppValue(k as CFString, "com.apple.dock" as CFString) as? Bool) ?? dflt }
        let h3 = pad("TrackpadThreeFingerHorizSwipeGesture") ?? 0, h4 = pad("TrackpadFourFingerHorizSwipeGesture") ?? 2
        let v3 = pad("TrackpadThreeFingerVertSwipeGesture") ?? 2, v4 = pad("TrackpadFourFingerVertSwipeGesture") ?? 2
        let pinch = (pad("TrackpadFourFingerPinchGesture") ?? 2) == 2 || (pad("TrackpadFiveFingerPinchGesture") ?? 2) == 2
        return [
            "h3": h3 == 1 ? "pages" : h3 == 2 ? "spaces" : "off",
            "h4": h4 == 2 ? "spaces" : "off",
            "v3": v3 == 2, "v4": v4 == 2,
            "mission": dock("showMissionControlGestureEnabled", true),
            "expose": dock("showAppExposeGestureEnabled", false),
            "launchpad": pinch && dock("showLaunchpadGestureEnabled", true),
            "desktop": pinch && dock("showDesktopGestureEnabled", true),
        ]
    }

    @discardableResult
    static func open(bundleID: String) -> Bool? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        return true
    }

    // MARK: Displays

    struct DisplayInfo {
        let id: CGDirectDisplayID
        let name: String
        let bounds: CGRect
        let pixelWidth: Int
        let pixelHeight: Int
        let isMain: Bool
        let isVirtual: Bool
        var json: [String: Any] {
            ["id": Int(id), "name": name, "w": bounds.width, "h": bounds.height, "pw": pixelWidth, "ph": pixelHeight,
             "main": isMain, "virtual": isVirtual]
        }
    }

    static func displays() -> [DisplayInfo] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let screens = NSScreen.screens
        return ids.map { id in
            let mode = CGDisplayCopyDisplayMode(id)
            let screen = screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
            let isVirtual = VirtualDisplay.shared.displayID == id
            return DisplayInfo(id: id, name: isVirtual ? "Extra display" : (screen?.localizedName ?? "Display \(id)"),
                               bounds: CGDisplayBounds(id), pixelWidth: mode?.pixelWidth ?? 0,
                               pixelHeight: mode?.pixelHeight ?? 0, isMain: CGDisplayIsMain(id) != 0, isVirtual: isVirtual)
        }
    }

    // MARK: Apps

    struct AppEntry { let name: String; let path: String; let bundleID: String }

    static func installedApps() -> [AppEntry] {
        let fm = FileManager.default
        var dirs = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"]
        dirs.append("/System/Library/CoreServices/Finder.app/..")
        var seen = Set<String>()
        var out: [AppEntry] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") && !item.hasPrefix(".") {
                let path = (dir as NSString).appendingPathComponent(item)
                let resolved = (path as NSString).standardizingPath
                guard let bundle = Bundle(path: resolved), let id = bundle.bundleIdentifier, !seen.contains(id) else { continue }
                if dir.hasSuffix("..") && item != "Finder.app" { continue }
                seen.insert(id)
                let name = FileManager.default.displayName(atPath: resolved).replacingOccurrences(of: ".app", with: "")
                out.append(AppEntry(name: name, path: resolved, bundleID: id))
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func icon(path: String, size: CGFloat = 96) -> String? {
        let img = NSWorkspace.shared.icon(forFile: path)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])?.base64EncodedString()
    }

    static func openApp(path: String) {
        let url = URL(fileURLWithPath: path)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg)
    }

    static var frontApp: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    // MARK: Menu commands (Accessibility)

    struct MenuCommand { let path: [String]; let shortcut: String; let enabled: Bool }

    /// Every command in the front app's menus, with its shortcut. The Apple menu is skipped.
    static func menuCommands(limit: Int = 1500) -> (app: String, bundleID: String, items: [MenuCommand])? {
        guard let app = frontApp, Input.trusted else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 1.0)
        guard let bar: AXUIElement = attr(axApp, kAXMenuBarAttribute) else { return nil }
        var out: [MenuCommand] = []
        let tops: [AXUIElement] = attr(bar, kAXChildrenAttribute) ?? []
        for top in tops.dropFirst() {
            let title: String = attr(top, kAXTitleAttribute) ?? ""
            walk(top, path: [title], depth: 0, into: &out, limit: limit)
            if out.count >= limit { break }
        }
        return (app.localizedName ?? "App", app.bundleIdentifier ?? "", out)
    }

    private static func walk(_ el: AXUIElement, path: [String], depth: Int, into out: inout [MenuCommand], limit: Int) {
        guard depth < 4, out.count < limit else { return }
        let children: [AXUIElement] = attr(el, kAXChildrenAttribute) ?? []
        for child in children {
            let role: String = attr(child, kAXRoleAttribute) ?? ""
            if role == kAXMenuRole as String { walk(child, path: path, depth: depth + 1, into: &out, limit: limit); continue }
            guard role == kAXMenuItemRole as String else { continue }
            let title: String = attr(child, kAXTitleAttribute) ?? ""
            if title.isEmpty { continue }
            let sub: [AXUIElement] = attr(child, kAXChildrenAttribute) ?? []
            if !sub.isEmpty {
                walk(child, path: path + [title], depth: depth + 1, into: &out, limit: limit)
                continue
            }
            let enabled: Bool = attr(child, kAXEnabledAttribute) ?? true
            out.append(MenuCommand(path: path + [title], shortcut: shortcut(child), enabled: enabled))
        }
    }

    private static func shortcut(_ el: AXUIElement) -> String {
        let char: String? = attr(el, kAXMenuItemCmdCharAttribute)
        let vk: Int? = attr(el, kAXMenuItemCmdVirtualKeyAttribute)
        let mods: Int = attr(el, kAXMenuItemCmdModifiersAttribute) ?? 0
        var key = char ?? ""
        if key.isEmpty, let vk { key = keyName(vk) }
        if key.isEmpty { return "" }
        var s = ""
        if mods & 4 != 0 { s += "⌃" }
        if mods & 2 != 0 { s += "⌥" }
        if mods & 1 != 0 { s += "⇧" }
        if mods & 8 == 0 { s += "⌘" }
        return s + (key == " " ? "Space" : key.uppercased())
    }

    private static func keyName(_ vk: Int) -> String {
        switch vk {
        case kVK_Return: return "↩"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Tab: return "⇥"
        default: return ""
        }
    }

    /// Presses a menu item found by its title path.
    static func runMenu(path: [String]) -> Bool {
        guard let app = frontApp, Input.trusted, path.count >= 2 else { return false }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 1.0)
        guard let bar: AXUIElement = attr(axApp, kAXMenuBarAttribute) else { return false }
        var current: AXUIElement = bar
        for (i, title) in path.enumerated() {
            var level: [AXUIElement] = attr(current, kAXChildrenAttribute) ?? []
            if i > 0, let menu = level.first, (attr(menu, kAXRoleAttribute) as String?) == kAXMenuRole as String {
                level = attr(menu, kAXChildrenAttribute) ?? []
            }
            guard let next = level.first(where: { (attr($0, kAXTitleAttribute) as String?) == title }) else { return false }
            current = next
        }
        return AXUIElementPerformAction(current, kAXPressAction as CFString) == .success
    }

    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success, let value else { return nil }
        if T.self == Int.self, let n = value as? NSNumber { return n.intValue as? T }
        if T.self == Bool.self, let n = value as? NSNumber { return n.boolValue as? T }
        return value as? T
    }

    // MARK: Windows (Accessibility)

    enum WindowResult: String { case ok, noWindow = "no-window", cantMove = "cant-move", noAccess = "no-access" }

    /// Snaps or moves the front window. `target` is the display the phone is viewing.
    static func window(_ action: String, target: CGDirectDisplayID) -> WindowResult {
        guard Input.trusted else { return .noAccess }
        guard let app = frontApp else { return .noWindow }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let win: AXUIElement = attr(axApp, kAXFocusedWindowAttribute) ?? (attr(axApp, kAXWindowsAttribute) as [AXUIElement]?)?.first else {
            return .noWindow
        }
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(win, kAXPositionAttribute as CFString, &settable)
        guard settable.boolValue else { return .cantMove }
        let current = frame(of: win)
        let all = displays()
        var dest = all.first { $0.id == target } ?? all.first { $0.isMain }!
        if action == "next", all.count > 1 {
            let sorted = all.sorted { $0.bounds.minX < $1.bounds.minX }
            let here = sorted.firstIndex { $0.bounds.intersects(current) && $0.bounds.contains(CGPoint(x: current.midX, y: current.midY)) } ?? 0
            dest = sorted[(here + 1) % sorted.count]
        }
        let area = visibleFrame(of: dest.id)
        var r: CGRect
        switch action {
        case "left": r = CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height)
        case "right": r = CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height)
        case "max": r = area
        case "center":
            let w = min(current.width, area.width), h = min(current.height, area.height)
            r = CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
        default: // "here", "next": keep the size, fit it on the destination
            let w = min(current.width, area.width), h = min(current.height, area.height)
            r = CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
        }
        setFrame(of: win, to: r)
        return .ok
    }

    private static func frame(of win: AXUIElement) -> CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        if let v: AXValue = attr(win, kAXPositionAttribute) { AXValueGetValue(v, .cgPoint, &origin) }
        if let v: AXValue = attr(win, kAXSizeAttribute) { AXValueGetValue(v, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }

    private static func setFrame(of win: AXUIElement, to r: CGRect) {
        var origin = r.origin, size = r.size
        // Position, size, then position again: moving between displays can clamp the size.
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, p) }
    }

    /// The display's area without the menu bar and Dock, in global top-left coordinates.
    static func visibleFrame(of id: CGDirectDisplayID) -> CGRect {
        let bounds = CGDisplayBounds(id)
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }),
              let mainHeight = NSScreen.screens.first?.frame.height else { return bounds }
        let vf = screen.visibleFrame
        return CGRect(x: vf.minX, y: mainHeight - vf.maxY, width: vf.width, height: vf.height)
    }

    // MARK: Received files

    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "co.zeit.hyper", "com.github.wez.wezterm", "org.alacritty", "io.alacritty", "com.microsoft.VSCode",
    ]

    /// Puts a received file where the user is working: images as images (⌃V in terminals, which is how
    /// Claude Code and Codex take them), other files as files (Finder-style), and in terminals as a path.
    static func paste(file url: URL, isImage: Bool) {
        let pb = NSPasteboard.general
        let front = frontApp?.bundleIdentifier ?? ""
        let inTerminal = terminalBundleIDs.contains(front)
        pb.clearContents()
        if inTerminal && !isImage {
            pb.setString(shellQuote(url.path), forType: .string)
        } else if isImage, let img = NSImage(contentsOf: url) {
            pb.writeObjects([url as NSURL, img])
        } else {
            pb.writeObjects([url as NSURL])
        }
        Clipboard.shared.ignoreCurrentChange()
        let input = Input.shared
        input.queue.async {
            usleep(80_000)
            if inTerminal && isImage { input.press(char: "v", mods: ["ctrl"]) } else { input.press(char: "v", mods: ["cmd"]) }
        }
    }

    static func shellQuote(_ s: String) -> String {
        s.rangeOfCharacter(from: CharacterSet(charactersIn: " '\"\\()&;$`!*?[]{}<>|#~")) == nil ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Helpers

    private static func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }
}

import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Turns the phone's touches and keys into real mouse and keyboard events on this Mac.
/// Needs Accessibility permission. Every event is posted from one serial queue, in order.
final class Input {
    static let shared = Input()
    let queue = DispatchQueue(label: "reach.input", qos: .userInteractive)

    /// The display the phone is looking at. The pointer stays inside it, unless it's pushed onto another display.
    var bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    /// Called on the input queue when the pointer is pushed past an edge onto another display, so the phone can show it.
    var onCrossDisplay: ((CGDirectDisplayID) -> Void)?
    private var leftDown = false
    private var rightDown = false
    private var heldFlags: CGEventFlags = []
    private var lastClickAt = Date.distantPast
    /// When Reach last sent an event, readable from any thread: input newer than this came from someone at the Mac.
    let lastPost = Locked(Date.distantPast)
    private let source = CGEventSource(stateID: .hidSystemState)

    static var trusted: Bool { AXIsProcessTrusted() }

    // MARK: Pointer

    var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Where Reach last put the pointer, and when. Readable from any thread.
    let placed = Locked<(p: CGPoint, at: Date)>((.zero, .distantPast))

    /// Where the pointer is, for the next event. The system's answer lags behind events Reach has just posted,
    /// and building on it made the pointer jump back mid-swipe, so while Reach is moving it, trust Reach's own record.
    var pointer: CGPoint {
        let last = placed.value
        return Date().timeIntervalSince(last.at) < 0.3 ? last.p : location
    }

    func moveBy(dx: Double, dy: Double) {
        var p = pointer
        if !bounds.contains(p) { p = CGPoint(x: bounds.midX, y: bounds.midY) }
        // Past an edge where macOS has another display (as arranged in System Settings › Displays), carry on onto it,
        // the way a mouse does. Edges with nothing beside them still stop the pointer.
        let want = CGPoint(x: p.x + dx, y: p.y + dy)
        if !bounds.contains(want), let (id, b) = Self.display(containing: want) {
            bounds = b
            move(to: want)
            onCrossDisplay?(id)
            return
        }
        p.x = min(max(p.x + dx, bounds.minX), bounds.maxX - 1)
        p.y = min(max(p.y + dy, bounds.minY), bounds.maxY - 1)
        move(to: p)
    }

    private static func display(containing p: CGPoint) -> (CGDirectDisplayID, CGRect)? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        for id in ids.prefix(Int(count)) where CGDisplayBounds(id).contains(p) { return (id, CGDisplayBounds(id)) }
        return nil
    }

    func moveTo(nx: Double, ny: Double) {
        let p = CGPoint(x: bounds.minX + min(max(nx, 0), 0.9999) * bounds.width,
                        y: bounds.minY + min(max(ny, 0), 0.9999) * bounds.height)
        move(to: p)
    }

    private func move(to p: CGPoint) {
        let type: CGEventType = leftDown ? .leftMouseDragged : rightDown ? .rightMouseDragged : .mouseMoved
        let button: CGMouseButton = rightDown ? .right : .left
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.flags = heldFlags
        placed.value = (p, Date())
        post(e)
    }

    /// button: 0 left, 1 right, 2 middle.
    func button(_ b: Int, down: Bool, clicks: Int = 1) {
        let p = pointer
        let (type, mb): (CGEventType, CGMouseButton) = {
            switch b {
            case 1: return (down ? .rightMouseDown : .rightMouseUp, .right)
            case 2: return (down ? .otherMouseDown : .otherMouseUp, .center)
            default: return (down ? .leftMouseDown : .leftMouseUp, .left)
            }
        }()
        if b == 0 { leftDown = down } else if b == 1 { rightDown = down }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: mb) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clicks)))
        e.flags = heldFlags
        post(e)
    }

    /// A mouse's side button: 3 is back, 4 is forward.
    func sideButton(_ n: Int64) {
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pointer, mouseButton: .center) else { continue }
            e.setIntegerValueField(.mouseEventButtonNumber, value: n)
            e.flags = heldFlags
            post(e)
        }
    }

    func click(_ b: Int, clicks: Int) {
        button(b, down: true, clicks: clicks)
        button(b, down: false, clicks: clicks)
        lastClickAt = Date()
    }

    func releaseButtons() {
        if leftDown { button(0, down: false) }
        if rightDown { button(1, down: false) }
    }

    /// Pixel scrolling like a trackpad. phase: 1 began, 2 changed, 4 ended. momentum: 1 begin, 2 continue, 3 end.
    func scroll(dx: Double, dy: Double, phase: Int, momentum: Int) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        e.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        if let f = CGEventField(rawValue: 99) { e.setIntegerValueField(f, value: Int64(phase)) }     // scroll phase
        if let f = CGEventField(rawValue: 123) { e.setIntegerValueField(f, value: Int64(momentum)) } // momentum phase
        e.location = pointer
        e.flags = heldFlags
        post(e)
    }

    // MARK: Keyboard

    static func flags(_ mods: [String]) -> CGEventFlags {
        var f: CGEventFlags = []
        for m in mods {
            switch m {
            case "cmd": f.insert(.maskCommand)
            case "shift": f.insert(.maskShift)
            case "opt", "alt": f.insert(.maskAlternate)
            case "ctrl": f.insert(.maskControl)
            case "fn": f.insert(.maskSecondaryFn)
            case "caps": f.insert(.maskAlphaShift)
            default: break
            }
        }
        return f
    }

    private static let modifierKeys: [String: (CGKeyCode, CGEventFlags)] = [
        "cmd": (CGKeyCode(kVK_Command), .maskCommand), "shift": (CGKeyCode(kVK_Shift), .maskShift),
        "opt": (CGKeyCode(kVK_Option), .maskAlternate), "ctrl": (CGKeyCode(kVK_Control), .maskControl),
        "fn": (CGKeyCode(kVK_Function), .maskSecondaryFn),
    ]

    /// A shortcut pressed the way a keyboard presses it: each modifier key goes down, then the key, then the
    /// modifiers come back up. macOS's own shortcuts (Mission Control, desktops) can ignore a key that only
    /// carries the modifier flags.
    func chord(_ code: CGKeyCode, mods: [String]) {
        var f = heldFlags
        let keys = mods.compactMap { Self.modifierKeys[$0] }.filter { !heldFlags.contains($0.1) }
        func flagsChanged(_ c: CGKeyCode) {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: c, keyDown: true) else { return }
            e.type = .flagsChanged
            e.flags = f
            post(e)
        }
        for (c, flag) in keys { f.insert(flag); flagsChanged(c); usleep(12_000) }
        key(code, mods: mods)
        usleep(12_000)
        for (c, flag) in keys.reversed() { f.remove(flag); flagsChanged(c) }
    }

    /// Holds a modifier down (or lets it go) until told otherwise, e.g. ⌘ while tapping Tab.
    func modifier(_ name: String, down: Bool) {
        guard let (code, flag) = Self.modifierKeys[name] else { return }
        if down { heldFlags.insert(flag) } else { heldFlags.remove(flag) }
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.type = .flagsChanged
        e.flags = heldFlags
        post(e)
    }

    /// When text was last typed. Terminals (Claude Code among them) treat a Return that lands right on the
    /// heels of typed text as part of a paste, so it becomes a new line ("\\") instead of sending.
    private var lastTypedAt = Date.distantPast

    func key(_ code: CGKeyCode, mods: [String] = [], down: Bool? = nil) {
        if code == CGKeyCode(kVK_Return), down != false {
            let since = Date().timeIntervalSince(lastTypedAt)
            if since < 0.15 { usleep(useconds_t((0.15 - since) * 1_000_000)) }
        }
        let f = Self.flags(mods).union(heldFlags)
        let isArrowOrFn = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End,
                           kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help].contains(Int(code))
        let send: (Bool) -> Void = { isDown in
            guard let e = CGEvent(keyboardEventSource: self.source, virtualKey: code, keyDown: isDown) else { return }
            var flags = f
            if isArrowOrFn { flags.insert(.maskSecondaryFn); flags.insert(.maskNumericPad) }
            e.flags = flags
            self.post(e)
        }
        if let down { send(down) } else { send(true); send(false) }
    }

    func releaseAllKeys() {
        for (name, (_, flag)) in Self.modifierKeys where heldFlags.contains(flag) { modifier(name, down: false) }
        heldFlags = []
        releaseButtons()
        // Turn Caps Lock off if it's on.
        if CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift) { key(CGKeyCode(kVK_CapsLock)) }
    }

    /// Presses the key that types `char` on the Mac's current layout, with extra modifiers (for ⌘C etc.).
    func press(char: String, mods: [String]) {
        let lower = char.lowercased()
        if let k = KeyLayout.shared.lookup(lower) ?? KeyLayout.shared.lookup(char) {
            var m = mods
            if k.shift && !m.contains("shift") && lower == char { m.append("shift") }
            if k.option && !m.contains("opt") { m.append("opt") }
            key(k.code, mods: m)
        } else if mods.isEmpty {
            type(text: char)
        }
    }

    /// Types text into the focused field. Characters the layout has keys for are pressed as keys, which
    /// terminals and games take more reliably; anything else (emoji, accents) goes in as a Unicode event.
    /// softBreaks: line breaks go in as Shift-Return, which starts a new line in chat apps (Claude, Slack, WhatsApp…)
    /// instead of sending each line as its own message. Text editors take it as a plain new line.
    func type(text: String, softBreaks: Bool = false) {
        for ch in text {
            let s = String(ch)
            if s == "\n" || s == "\r\n" || s == "\r" { lastTypedAt = Date(); key(CGKeyCode(kVK_Return), mods: softBreaks ? ["shift"] : []); continue }
            if s == "\t" { key(CGKeyCode(kVK_Tab)); continue }
            if let k = KeyLayout.shared.lookup(s) {
                var mods: [String] = []
                if k.shift { mods.append("shift") }
                if k.option { mods.append("opt") }
                key(k.code, mods: mods)
            } else {
                let utf16 = Array(s.utf16)
                for down in [true, false] {
                    guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                    e.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                    e.flags = []
                    post(e)
                }
            }
            if text.count > 40 { usleep(1500) }
        }
        if !text.isEmpty { lastTypedAt = Date() }
    }

    func backspace(_ n: Int) {
        for _ in 0..<max(0, min(n, 5000)) { key(CGKeyCode(kVK_Delete)) }
    }

    /// Volume, brightness and media keys go in as "system defined" events, like a Mac keyboard's top row.
    func media(_ name: String) {
        let codes: [String: Int32] = [
            "volup": 0, "voldown": 1, "brightup": 2, "brightdown": 3, "mute": 7, "play": 16, "next": 17,
            "prev": 18, "illumup": 21, "illumdown": 22,
        ]
        guard let code = codes[name] else { return }
        for down in [true, false] {
            let data1 = Int((code << 16) | ((down ? 0xA : 0xB) << 8))
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                        modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                                        timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            if let cg = ev?.cgEvent { post(cg) }
        }
    }

    private func post(_ e: CGEvent) {
        e.post(tap: .cghidEventTap)
        lastPost.value = Date()
    }
}

/// Which key (and modifiers) types each character on the Mac's current keyboard layout, from UCKeyTranslate.
final class KeyLayout {
    static let shared = KeyLayout()
    struct Key { let code: CGKeyCode; let shift: Bool; let option: Bool }
    private var map: [String: Key] = [:]
    private let lock = NSLock()
    private(set) var layoutName = "U.S."

    private init() {
        DispatchQueue.main.async { self.rebuild() }
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { [weak self] _ in self?.rebuild() }
    }

    func lookup(_ s: String) -> Key? {
        lock.lock(); defer { lock.unlock() }
        return map[s]
    }

    /// Must run on the main thread (Text Input Sources).
    func rebuild() {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return }
        if let namePtr = TISGetInputSourceProperty(src, kTISPropertyLocalizedName) {
            layoutName = Unmanaged<CFString>.fromOpaque(namePtr).takeUnretainedValue() as String
        }
        guard let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var m: [String: Key] = [:]
        data.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            // Plain keys win over shifted ones, shifted over option.
            let states: [(UInt32, Bool, Bool)] = [(0, false, false), (UInt32(shiftKey >> 8) & 0xFF, true, false),
                                                  (UInt32(optionKey >> 8) & 0xFF, false, true),
                                                  (UInt32((shiftKey | optionKey) >> 8) & 0xFF, true, true)]
            for (mod, shift, opt) in states {
                for code in 0..<128 where ![kVK_Return, kVK_Tab, kVK_Space, kVK_Delete, kVK_Escape, kVK_ANSI_KeypadEnter].contains(code) {
                    // Skip the keypad so digits come from the main row.
                    if (65...92).contains(code) { continue }
                    var dead: UInt32 = 0
                    var len = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let st = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), mod, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
                    guard st == noErr, len > 0 else { continue }
                    let s = String(utf16CodeUnits: chars, count: len)
                    if m[s] == nil { m[s] = Key(code: CGKeyCode(code), shift: shift, option: opt) }
                }
            }
        }
        m[" "] = Key(code: CGKeyCode(kVK_Space), shift: false, option: false)
        lock.lock(); map = m; lock.unlock()
    }
}

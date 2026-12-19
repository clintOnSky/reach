import AppKit
import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI

@main
struct ReachApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject private var server = ReachServer.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView()
        } label: {
            Image(systemName: server.connectedName != nil ? "iphone.radiowaves.left.and.right" : "iphone")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = KeyLayout.shared
        PhoneMic.shared.restoreAfterCrash()
        ReachServer.shared.start()
        // The first time, show a window: a menu-bar-only app otherwise seems not to open at all, and on a MacBook with a
        // full menu bar its icon can sit hidden behind the notch.
        if !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            showWindow()
        }
    }

    /// Opening Reach again (Finder, Launchpad, Spotlight) while it runs shows its window, so it's never out of reach.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Reach"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: WindowView())
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Input.shared.queue.sync { Input.shared.releaseAllKeys() }
        DisplayDimmer.shared.restore()
        PhoneMic.shared.stop()
        VirtualDisplay.shared.destroy()
    }
}

/// The user's choices, mirrored for SwiftUI and written straight through to Settings.
final class Prefs: ObservableObject {
    private let s = Settings.shared
    @Published var allowControl: Bool { didSet { s.allowControl = allowControl; ReachServer.shared.controlSettingChanged() } }
    @Published var shareClipboard: Bool { didSet { s.shareClipboard = shareClipboard } }
    @Published var allowSound: Bool {
        didSet {
            guard allowSound != oldValue else { return }
            s.allowSound = allowSound
            ReachServer.shared.soundSettingChanged(announce: true)
        }
    }
    @Published var keepAwake: Bool { didSet { s.keepAwake = keepAwake; ReachServer.shared.applyKeepAwake() } }
    @Published var pasteSentFiles: Bool { didSet { s.pasteSentFiles = pasteSentFiles } }
    @Published var keepMacQuiet: Bool {
        didSet {
            s.keepMacQuiet = keepMacQuiet
            // Turned on here, at the Mac: macOS asks for its permission now rather than mid-session.
            if keepMacQuiet, #available(macOS 14.2, *), ReachServer.shared.connectedName == nil { MacAudioTap.requestPermission() }
            ReachServer.shared.soundSettingChanged()
        }
    }
    @Published var darkenOthers: Bool { didSet { s.darkenOthers = darkenOthers; if !darkenOthers { DisplayDimmer.shared.restore() } } }
    @Published var clipOK = Clipboard.canRead
    @Published var disconnectAction: DisconnectAction { didSet { s.disconnectAction = disconnectAction } }
    @Published var sharing: Bool { didSet { if sharing != s.sharing { ReachServer.shared.setSharing(sharing) } } }
    @Published var startAtLogin: Bool {
        didSet {
            let on = [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
            guard startAtLogin != on else { return }
            do { if startAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { log("login item:", error.localizedDescription) }
            loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
        }
    }
    /// macOS turned the login item off in System Settings › General › Login Items (or wants it approved there).
    @Published var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    @Published var phoneMicAsDefault: Bool { didSet { s.phoneMicAsDefault = phoneMicAsDefault } }
    @Published var micInstalled = PhoneMic.shared.installed
    @Published var micNeedsUpdate = PhoneMic.shared.needsUpdate
    @Published var micBusy = false
    @Published var micMessage = ""
    @Published var passwordSaved = MacPassword.isSaved
    @Published var screenOK = CGPreflightScreenCaptureAccess()
    @Published var accessOK = AXIsProcessTrusted()

    init() {
        allowControl = s.allowControl
        shareClipboard = s.shareClipboard
        allowSound = s.allowSound
        keepAwake = s.keepAwake
        pasteSentFiles = s.pasteSentFiles
        keepMacQuiet = s.keepMacQuiet
        darkenOthers = s.darkenOthers
        phoneMicAsDefault = s.phoneMicAsDefault
        disconnectAction = s.disconnectAction
        sharing = s.sharing
        startAtLogin = [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
    }

    func refreshPermissions() {
        screenOK = CGPreflightScreenCaptureAccess()
        accessOK = AXIsProcessTrusted()
        passwordSaved = MacPassword.isSaved
        clipOK = Clipboard.canRead
        micInstalled = PhoneMic.shared.installed
        micNeedsUpdate = PhoneMic.shared.needsUpdate
        loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    }

    func installMic(remove: Bool = false) {
        micBusy = true; micMessage = ""
        let done: (String?) -> Void = { [weak self] err in
            guard let self else { return }
            self.micBusy = false
            self.refreshPermissions()
            if let err { self.micMessage = err; return }
            if remove { self.micMessage = "Removed."; return }
            // Core Audio takes a moment to come back and list the new device.
            self.micMessage = "Installing…"
            func check(_ tries: Int) {
                if PhoneMic.shared.deviceVisible { self.micMessage = "Ready. Turn on the microphone button on the phone."; return }
                if tries == 0 { self.micMessage = "Installed, but macOS hasn't listed it yet. Restart the Mac if it doesn't show up."; return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { check(tries - 1) }
            }
            check(10)
        }
        if remove { PhoneMic.shared.uninstall(completion: done) } else { PhoneMic.shared.install(completion: done) }
    }
}

/// Reach's menu, in a window, with a word on where Reach lives.
struct WindowView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "iphone").font(.title3)
                Text("Reach is running. It lives in the menu bar at the top of the screen, as this icon. If you can't see it there, the menu bar is full (on a MacBook, icons hide behind the notch): open Reach again from Applications to bring back this window.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(width: 340, alignment: .leading)
            Divider()
            MenuView()
        }
    }
}

struct MenuView: View {
    @ObservedObject private var server = ReachServer.shared
    @StateObject private var prefs = Prefs()
    @State private var selectedIP: String?
    @State private var password = ""
    @State private var showPasswordField = false
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var ip: String? {
        if let sel = selectedIP, server.addresses.contains(where: { $0.ip == sel }) { return sel }
        return server.primaryIP
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !prefs.screenOK || !prefs.accessOK { permissions }
            if prefs.sharing { connectCard }
            if let name = server.connectedName {
                HStack {
                    Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(.green)
                    Text("\(name) is connected").font(.callout)
                    Spacer()
                    Button("Disconnect") { server.disconnectAll() }.controlSize(.small)
                }
            }
            Divider()
            options
            Divider()
            passwordSection
            if !server.devices.isEmpty { Divider(); devicesSection }
            Divider()
            HStack {
                Button("Open Downloads/Reach") {
                    let f = Settings.shared.saveFolder
                    try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(f)
                }
                Spacer()
                Button("Quit Reach") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 340)
        .onReceive(timer) { _ in prefs.refreshPermissions() }
        .onAppear { prefs.refreshPermissions() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reach").font(.headline)
                Text(server.lastError ?? server.status)
                    .font(.caption)
                    .foregroundStyle(server.lastError != nil ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: $prefs.sharing).toggleStyle(.switch).labelsHidden()
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Reach needs two permissions").font(.subheadline.weight(.semibold))
            if !prefs.screenOK {
                permissionRow("Screen Recording", detail: "to show your screen on your devices") {
                    if !CGRequestScreenCaptureAccess() {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                }
            }
            if !prefs.accessOK {
                permissionRow("Accessibility", detail: "to move the pointer and type") {
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    if !AXIsProcessTrustedWithOptions(opts) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }
            Text("After allowing Screen Recording, quit and reopen Reach.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }

    private func permissionRow(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.callout)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Allow…", action: action).controlSize(.small)
        }
    }

    @ViewBuilder private var connectCard: some View {
        if let ip, server.running {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    if let qr = QR.image(server.setupURL(ip: ip)) {
                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 132, height: 132)
                            .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Add a device").font(.subheadline.weight(.semibold))
                        Text("Scan with a phone's camera, or open this on the device (phone, tablet or TV):").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text("http://\(ip):\(Settings.shared.setupPort)")
                                .font(.caption.monospaced()).textSelection(.enabled)
                            CopyButton(text: server.setupURL(ip: ip), help: "Copy the setup link, with today's pairing code built in")
                        }
                        Text("Pairing code").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                        Text(server.code.map { String($0) }.joined(separator: " "))
                            .font(.title3.monospacedDigit().weight(.semibold)).textSelection(.enabled)
                    }
                }
                if server.addresses.count > 1 {
                    Picker("Network", selection: Binding(get: { ip }, set: { selectedIP = $0 })) {
                        ForEach(server.addresses, id: \.ip) { a in
                            Text(a.isTailscale ? "Tailscale · \(a.ip)" : "\(a.name) · \(a.ip)").tag(a.ip)
                        }
                    }
                    .font(.caption)
                }
                HStack(spacing: 6) {
                    Text("Already set up? Open \(server.appURL(ip: ip))")
                        .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                    CopyButton(text: server.appURL(ip: ip), help: "Copy the link for devices that are already set up")
                }
            }
        } else if server.running {
            Text("Connect this Mac to Wi-Fi or Ethernet to add a device.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Open Reach when this Mac starts (at login)", isOn: $prefs.startAtLogin)
            if prefs.startAtLogin && prefs.loginNeedsApproval {
                HStack {
                    Text("macOS needs you to allow it: turn Reach on under Login Items.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open…") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
                }.padding(.leading, 18)
            }
            Toggle("Let devices control this Mac", isOn: $prefs.allowControl)
            Toggle("Share the clipboard", isOn: $prefs.shareClipboard)
            if prefs.shareClipboard && !prefs.clipOK {
                HStack {
                    Text("Copy from this Mac: choose Always Allow when macOS asks, so your devices can get what you copy here.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Allow…") {
                        Clipboard.requestAccess()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { prefs.refreshPermissions() }
                    }.controlSize(.small)
                }.padding(.leading, 18)
            }
            Toggle("Play Mac sound on the device", isOn: $prefs.allowSound)
            if #available(macOS 14.2, *), prefs.allowSound {
                Toggle("Keep the Mac quiet while the device plays it", isOn: $prefs.keepMacQuiet).padding(.leading, 18)
            }
            micOptions
            Toggle("Darken other screens with the extra display", isOn: $prefs.darkenOthers)
            Toggle("Paste files sent from the phone", isOn: $prefs.pasteSentFiles)
            Toggle("Keep the Mac awake while sharing", isOn: $prefs.keepAwake)
            HStack {
                Text("When the device disconnects")
                Spacer()
                Picker("", selection: $prefs.disconnectAction) {
                    ForEach(DisconnectAction.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 150)
            }
            if prefs.disconnectAction != .nothing {
                Text("Waits a minute first, in case it reconnects.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .font(.callout)
    }

    /// The phone as this Mac's microphone, for calls. Needs the Reach Microphone driver, installed once.
    @ViewBuilder private var micOptions: some View {
        if prefs.micInstalled {
            Toggle("Use the phone's microphone as this Mac's", isOn: $prefs.phoneMicAsDefault)
            HStack(spacing: 6) {
                Text(prefs.phoneMicAsDefault ? "While it's on, calls pick it up on their own." : "Pick “Reach Microphone” in the call app.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if prefs.micNeedsUpdate { Button("Update…") { prefs.installMic() }.controlSize(.small).disabled(prefs.micBusy) }
                Button("Remove…") { prefs.installMic(remove: true) }.controlSize(.small).disabled(prefs.micBusy)
            }.padding(.leading, 18)
        } else if PhoneMic.bundledURL != nil {
            HStack {
                Text("Use the phone as this Mac's microphone").foregroundStyle(.secondary)
                Spacer()
                Button("Install…") { prefs.installMic() }.controlSize(.small).disabled(prefs.micBusy)
            }
            Text("Adds “Reach Microphone” for calls. macOS asks for your password, and the Mac's sound stops for a second.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !prefs.micMessage.isEmpty {
            Text(prefs.micMessage).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 18)
        }
    }

    private var passwordSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Unlock from the phone").font(.callout)
                Spacer()
                if prefs.passwordSaved && !showPasswordField {
                    Label("Password saved", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                    Button("Remove") { MacPassword.delete(); prefs.refreshPermissions() }.controlSize(.small)
                } else if !showPasswordField {
                    Button("Set up…") { showPasswordField = true }.controlSize(.small)
                }
            }
            if showPasswordField {
                HStack {
                    SecureField("Mac login password", text: $password).textFieldStyle(.roundedBorder)
                        .onSubmit(savePassword)
                    Button("Save", action: savePassword).controlSize(.small).disabled(password.isEmpty)
                    Button("Cancel") { password = ""; showPasswordField = false }.controlSize(.small)
                }
                Text("Kept in this Mac's Keychain. Reach types it into the lock screen when you tap Unlock.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func savePassword() {
        guard !password.isEmpty else { return }
        _ = MacPassword.save(password)
        password = ""
        showPasswordField = false
        prefs.refreshPermissions()
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Paired devices").font(.callout)
            ForEach(server.devices, id: \.id) { d in
                HStack {
                    Image(systemName: d.name.localizedCaseInsensitiveContains("TV") ? "tv" : d.name.localizedCaseInsensitiveContains("iPad") ? "ipad" : "iphone").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(d.name).font(.callout)
                        if let seen = d.lastSeen {
                            Text("Last used \(seen.formatted(.relative(presentation: .named)))").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Forget") { Pairing.shared.forget(d.id) }.controlSize(.small)
                }
            }
        }
    }
}

/// A small copy icon that turns into a tick for a moment after copying.
struct CopyButton: View {
    let text: String
    var help = "Copy"
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                .labelStyle(.iconOnly).foregroundStyle(copied ? Color.green : Color.accentColor)
                .frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).help(copied ? "Copied" : help)
    }
}

enum QR {
    static func image(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

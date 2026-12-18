import AppKit
import CoreAudio
import os

/// The phone as the Mac's microphone.
///
/// The phone sends its microphone as 24 kHz mono 16-bit sound. Reach plays it into the output side of the
/// "Reach Microphone" virtual device (Driver/ReachMicrophone.c), and the device's input side, the microphone that
/// call apps see, gives the same sound back. Nothing is played through the Mac's speakers.
///
/// A small jitter buffer evens out the network: it waits for about 60 ms before playing, drops back to 100 ms if
/// more than 300 ms piles up (so the delay can't grow during a long call), and goes quiet and refills if it runs dry.
final class PhoneMic {
    static let shared = PhoneMic()

    static let deviceUID = "ReachMicrophone_UID"
    static let driverName = "ReachMicrophone.driver"
    static let installedURL = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/" + driverName)
    static var bundledURL: URL? {
        let u = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/Audio/" + driverName)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    enum StartResult: String { case on, notInstalled, error }

    private(set) var running = false
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var previousInput: AudioObjectID?

    // Jitter buffer, in 24 kHz samples. Written by the network queue, read by the device's IO thread.
    private let lock = OSAllocatedUnfairLock()
    private static let capacity = 24_000 * 2
    private var ring = [Float](repeating: 0, count: PhoneMic.capacity)
    private var readPos = 0, count = 0
    private var primed = false
    private static let prefill = 24_000 * 60 / 1000, high = 24_000 * 300 / 1000, trimTo = 24_000 * 100 / 1000
    // 24 kHz → the device's 48 kHz: each input sample makes two output frames, the first halfway from the last one.
    private var prev: Float = 0
    private var cur: Float = 0
    private var half = false

    // MARK: Driver

    var installed: Bool { FileManager.default.fileExists(atPath: Self.installedURL.path) }
    var deviceVisible: Bool { Self.findDevice() != nil }

    private static func version(_ url: URL) -> String? {
        (NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any])?["CFBundleVersion"] as? String
    }
    /// The copy in /Library is older (or newer) than the one inside this Reach.
    var needsUpdate: Bool {
        guard installed, let b = Self.bundledURL else { return false }
        return Self.version(b) != Self.version(Self.installedURL)
    }

    /// Copies the driver into /Library/Audio/Plug-Ins/HAL and restarts Core Audio so it appears. macOS asks for the
    /// Mac's password. The Mac's sound stops for a second while Core Audio restarts.
    func install(completion: @escaping (String?) -> Void) {
        guard let src = Self.bundledURL else { completion("This copy of Reach doesn't include the microphone driver."); return }
        let dest = Self.installedURL.path
        runAsAdmin("rm -rf \(q(dest)) && /bin/cp -R \(q(src.path)) \(q(dest)) && /usr/sbin/chown -R root:wheel \(q(dest)) && /usr/bin/killall coreaudiod",
                   prompt: "Reach wants to add its phone microphone to this Mac.", completion: completion)
    }

    func uninstall(completion: @escaping (String?) -> Void) {
        stop()
        runAsAdmin("rm -rf \(q(Self.installedURL.path)) && /usr/bin/killall coreaudiod",
                   prompt: "Reach wants to remove its phone microphone from this Mac.", completion: completion)
    }

    private func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func runAsAdmin(_ cmd: String, prompt: String, completion: @escaping (String?) -> Void) {
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let p = prompt.replacingOccurrences(of: "\"", with: "\\\"")
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: "do shell script \"\(escaped)\" with prompt \"\(p)\" with administrator privileges")?.executeAndReturnError(&err)
            let msg: String?
            if let err {
                let n = err[NSAppleScript.errorNumber] as? Int ?? 0
                msg = n == -128 ? "" : (err[NSAppleScript.errorMessage] as? String ?? "It didn't work.")   // -128: Cancel
            } else { msg = nil }
            DispatchQueue.main.async { completion(msg) }
        }
    }

    static func findDevice() -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = deviceUID as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return err == noErr && id != kAudioObjectUnknown ? id : nil
    }

    // MARK: The Mac's default microphone

    private static func defaultInput() -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    @discardableResult
    private static func setDefaultInput(_ id: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &v) == noErr
    }

    private static func uid(of id: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFString?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &s) == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    private static func device(uid: String) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var u = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = withUnsafeMutablePointer(to: &u) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return err == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private static let savedInputKey = "phoneMicPreviousInputUID"

    /// If Reach quit while it had made the phone the Mac's microphone, put the old one back.
    func restoreAfterCrash() {
        guard let saved = UserDefaults.standard.string(forKey: Self.savedInputKey) else { return }
        UserDefaults.standard.removeObject(forKey: Self.savedInputKey)
        if let mine = Self.findDevice(), Self.defaultInput() == mine, let old = Self.device(uid: saved) { Self.setDefaultInput(old) }
    }

    // MARK: Start / stop (main thread)

    func start() -> StartResult {
        if running { return .on }
        guard let dev = Self.findDevice() else { return installed ? .error : .notInstalled }
        deviceID = dev
        lock.withLockUnchecked { readPos = 0; count = 0; primed = false; prev = 0; cur = 0; half = false }

        var proc: AudioDeviceIOProcID?
        let err = AudioDeviceCreateIOProcIDWithBlock(&proc, dev, nil) { [weak self] _, _, _, outData, _ in
            self?.render(outData)
        }
        guard err == noErr, let proc else { return .error }
        procID = proc
        guard AudioDeviceStart(dev, proc) == noErr else {
            AudioDeviceDestroyIOProcID(dev, proc); procID = nil
            return .error
        }
        running = true

        if Settings.shared.phoneMicAsDefault, let old = Self.defaultInput(), old != dev {
            previousInput = old
            if let u = Self.uid(of: old) { UserDefaults.standard.set(u, forKey: Self.savedInputKey) }
            Self.setDefaultInput(dev)
        }
        return .on
    }

    func stop() {
        guard running else { return }
        running = false
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        procID = nil
        if let old = previousInput {
            // Only put it back if nobody changed it in the meantime.
            if Self.defaultInput() == deviceID { Self.setDefaultInput(old) }
            previousInput = nil
        }
        UserDefaults.standard.removeObject(forKey: Self.savedInputKey)
    }

    // MARK: Sound

    /// 16-bit little-endian mono samples at 24 kHz, from the network queue.
    func push(_ pcm: Data) {
        guard running else { return }
        let n = pcm.count / 2
        guard n > 0 else { return }
        lock.withLockUnchecked {
            pcm.withUnsafeBytes { raw in
                let src = raw.bindMemory(to: Int16.self)
                var w = (readPos + count) % Self.capacity
                for i in 0..<n {
                    ring[w] = Float(Int16(littleEndian: src[i])) / 32768
                    w += 1; if w == Self.capacity { w = 0 }
                }
            }
            count += n
            if count > Self.capacity { readPos = (readPos + count - Self.capacity) % Self.capacity; count = Self.capacity }
            if count > Self.high { readPos = (readPos + count - Self.trimTo) % Self.capacity; count = Self.trimTo }
            if !primed && count >= Self.prefill { primed = true }
        }
    }

    /// The device's IO thread: fill its output (48 kHz, float, interleaved) from the jitter buffer.
    private func render(_ out: UnsafeMutablePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(out)
        guard let buf = abl.first, let data = buf.mData else { return }
        let ch = max(Int(buf.mNumberChannels), 1)
        let frames = Int(buf.mDataByteSize) / (ch * MemoryLayout<Float>.size)
        let dst = data.assumingMemoryBound(to: Float.self)
        lock.withLockUnchecked {
            // Each input sample feeds two frames, so this cycle needs about half as many samples as frames.
            if !primed || count < (frames + 1) / 2 {
                primed = false
                memset(data, 0, Int(buf.mDataByteSize))
                return
            }
            for f in 0..<frames {
                let v: Float
                if !half {
                    cur = ring[readPos]; readPos += 1; if readPos == Self.capacity { readPos = 0 }; count -= 1
                    v = (prev + cur) * 0.5
                    half = true
                } else {
                    v = cur; prev = cur; half = false
                }
                for c in 0..<ch { dst[f * ch + c] = v }
            }
        }
    }
}

import AppKit
import CoreAudio
import AudioToolbox

/// Captures everything the Mac plays and keeps its speakers quiet while it does, so the sound moves to the phone
/// instead of playing in both places. Uses a Core Audio process tap (macOS 14.2+) set to mute what it taps; when
/// the tap stops, the Mac plays out loud again. macOS asks once (at the Mac) for "audio capture" permission.
///
/// Output matches ScreenStreamer's sound: 24 kHz, 16-bit, mono PCM.
@available(macOS 14.2, *)
final class MacAudioTap {
    static let shared = MacAudioTap()

    /// Keyboard-click apps sound wrong on the phone (the clicks arrive late), so they keep playing on the Mac.
    private static let excludedBundleIDs = ["com.henrikruscon.Klack"]
    private static let excludedNames = ["Mechvibes", "Tickeys"]

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "reach.mac-audio-tap", qos: .userInteractive)
    private var onAudio: ((Data) -> Void)?
    private var sourceRate: Double = 48_000
    private var channels = 2
    private var interleaved = true
    private var phase: Double = 0 // position of the next output sample, in input samples
    private var last: Float = 0
    private(set) var running = false

    /// Starts capturing. Throws if macOS refuses the tap; the caller then falls back to ScreenCaptureKit sound.
    func start(onAudio: @escaping (Data) -> Void) throws {
        stop()
        self.onAudio = onAudio

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.excludedProcesses())
        desc.name = "Reach device sound"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(desc, &tap), "create the sound tap")
        tapID = tap

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &format), "read the tap's format")
        guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
            stop(); throw err("The Mac's sound format isn't supported")
        }
        sourceRate = format.mSampleRate
        channels = max(1, Int(format.mChannelsPerFrame))
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        phase = 0

        let outputUID = try Self.defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Reach device sound",
            kAudioAggregateDeviceUIDKey: "local.reach.tap." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg), "set up the sound device")
        aggregateID = agg

        var proc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.handle(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        }, "listen to the sound device")
        procID = proc
        try check(AudioDeviceStart(aggregateID, procID), "start the sound device")
        running = true
        log("mac sound: tap started at", sourceRate, "Hz,", channels, "channels")
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        if running { log("mac sound: tap stopped") }
        running = false
        onAudio = nil
    }

    /// Called from the menu with the user at the Mac: running the tap briefly makes macOS ask for permission there.
    static func requestPermission() {
        do {
            try shared.start { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if shared.onAudio != nil { shared.stop() } }
        } catch {
            log("mac sound: permission check failed:", error.localizedDescription)
        }
    }

    // MARK: Conversion

    /// Any rate, any channel count in; 24 kHz mono 16-bit out, by linear interpolation.
    private func handle(_ buffers: UnsafeMutableAudioBufferListPointer) {
        guard let onAudio, let first = buffers.first, let p = first.mData?.assumingMemoryBound(to: Float.self) else { return }
        let frames: Int
        var mono: [Float]
        if interleaved {
            frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
            mono = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += p[i * channels + c] }
                mono[i] = sum / Float(channels)
            }
        } else {
            frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            mono = [Float](repeating: 0, count: frames)
            var used = 0
            for b in buffers {
                guard let q = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for i in 0..<frames { mono[i] += q[i] }
                used += 1
            }
            if used > 1 { for i in 0..<frames { mono[i] /= Float(used) } }
        }
        guard frames > 0 else { return }
        let step = sourceRate / 24_000
        var out = [Int16]()
        out.reserveCapacity(Int(Double(frames) / step) + 2)
        // phase is measured from the previous buffer's last sample (index -1).
        while phase < Double(frames) {
            let pos = phase - 1
            let i = Int(pos.rounded(.down))
            let t = Float(pos - Double(i))
            let a = i < 0 ? last : mono[i]
            let b = i + 1 < frames ? mono[i + 1] : mono[frames - 1]
            let v = a + (b - a) * t
            out.append(Int16(max(-1, min(1, v)) * 32767).littleEndian)
            phase += step
        }
        phase -= Double(frames)
        last = mono[frames - 1]
        guard !out.isEmpty else { return }
        onAudio(out.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    // MARK: Helpers

    private static func excludedProcesses() -> [AudioObjectID] {
        var pids = [ProcessInfo.processInfo.processIdentifier]
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier, excludedBundleIDs.contains(id) { pids.append(app.processIdentifier) }
            else if let name = app.localizedName, excludedNames.contains(name) { pids.append(app.processIdentifier) }
        }
        return pids.compactMap(processObject(pid:))
    }

    private static func processObject(pid: pid_t) -> AudioObjectID? {
        var pid = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj)
        return st == noErr && obj != kAudioObjectUnknown ? obj : nil
    }

    private static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr else {
            throw MacAudioTap.err("No sound output on this Mac")
        }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioDevicePropertyDeviceUID
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid) == noErr, let uid else {
            throw MacAudioTap.err("No sound output on this Mac")
        }
        return uid.takeRetainedValue() as String
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else {
            stop()
            throw Self.err("Couldn't \(what) (\(status))")
        }
    }

    private func err(_ msg: String) -> Error { Self.err(msg) }
    private static func err(_ msg: String) -> Error {
        NSError(domain: "Reach", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}

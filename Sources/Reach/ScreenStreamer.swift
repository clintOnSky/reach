import AppKit
import CoreImage
import CoreMedia
import ScreenCaptureKit
import VideoToolbox

/// Captures one display (ScreenCaptureKit), encodes it as low-latency H.264 (VideoToolbox), and hands
/// encoded frames and the Mac's sound to `sink`. Frames only come when the screen changes; a still screen
/// gets one sharper keyframe a moment later.
final class ScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate {
    enum Quality: String { case low, normal, auto, high }  // normal: a steady 7 Mbps; auto: follows the network

    struct VideoConfig { let codec: String; let width: Int; let height: Int; let description: Data? }

    var onConfig: ((VideoConfig) -> Void)?
    var onVideo: ((_ data: Data, _ key: Bool, _ ptsMs: UInt32) -> Void)?
    var onAudio: ((Data) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var displayID: CGDirectDisplayID = CGMainDisplayID()
    private var stream: SCStream?
    private var session: VTCompressionSession?
    private let videoQueue = DispatchQueue(label: "reach.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "reach.audio", qos: .userInteractive)
    private var width = 0, height = 0
    private var forceKey = true
    private var lastAvcC: Data?
    private var jpegMode = false
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    private var lastPixelBuffer: CVPixelBuffer?
    private var refreshWork: DispatchWorkItem?
    private var quality: Quality = .auto
    private var audioOn = false
    private var lastJPEGAt = Date.distantPast
    private var startTime = CACurrentMediaTime()
    private(set) var running = false

    // MARK: Control

    /// Counts starts and stops. Restarts come from several places at once (connecting, a display or quality change, the
    /// sound switch). They run one at a time, in order, and one that a newer start or a stop has replaced is skipped:
    /// overlapping, an older one finishing last brought back its settings or left a capture that nothing stopped.
    private let generation = Locked(0)
    private let queueLock = NSLock()
    private var lastStart: Task<Void, Never>?

    func start(display: CGDirectDisplayID, quality: Quality, jpeg: Bool, audio: Bool) async throws {
        let gen = generation.withLock { $0 += 1; return $0 }
        let mine = enqueue { previous in
            Task<Void, Error> {
                await previous?.value
                guard self.generation.value == gen else { return }
                try await self.startNow(gen: gen, display: display, quality: quality, jpeg: jpeg, audio: audio)
            }
        }
        try await mine.value
    }

    /// Makes the next start wait for the one before it.
    private func enqueue(_ make: (Task<Void, Never>?) -> Task<Void, Error>) -> Task<Void, Error> {
        queueLock.lock(); defer { queueLock.unlock() }
        let mine = make(lastStart)
        lastStart = Task { _ = try? await mine.value }
        return mine
    }

    private func startNow(gen: Int, display: CGDirectDisplayID, quality: Quality, jpeg: Bool, audio: Bool) async throws {
        await stopAsync()
        guard generation.value == gen else { return }
        self.displayID = display
        self.quality = quality
        self.jpegMode = jpeg
        self.audioOn = audio
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard generation.value == gen else { return }
        guard let scDisplay = content.displays.first(where: { $0.displayID == display }) ?? content.displays.first else {
            throw NSError(domain: "Reach", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display to share"])
        }
        displayID = scDisplay.displayID
        let mode = CGDisplayCopyDisplayMode(scDisplay.displayID)
        let pxW = mode?.pixelWidth ?? scDisplay.width * 2
        let pxH = mode?.pixelHeight ?? scDisplay.height * 2
        let maxSide: Int = jpeg ? 1600 : (quality == .high ? 3200 : quality == .low ? 1280 : 2048)
        let scale = min(1.0, Double(maxSide) / Double(max(pxW, pxH)))
        // H.264 wants even sizes; multiples of 16 avoid padding artifacts on some decoders.
        width = max(16, Int(Double(pxW) * scale) / 2 * 2)
        height = max(16, Int(Double(pxH) * scale) / 2 * 2)

        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: jpeg ? 20 : 60)
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.queueDepth = 5
        cfg.showsCursor = false // the phone draws the pointer itself, so it moves without video delay
        cfg.scalesToFit = true
        cfg.capturesAudio = audio
        cfg.sampleRate = 48000
        cfg.channelCount = 2
        cfg.excludesCurrentProcessAudio = true

        let excluded = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excluded, exceptingWindows: [])
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        videoQueue.sync {
            self.makeEncoder()
            self.forceKey = true
            self.lastAvcC = nil
            self.lastPixelBuffer = nil
        }
        if jpeg { onConfig?(VideoConfig(codec: "jpeg", width: width, height: height, description: nil)) }
        try await s.startCapture()
        guard generation.value == gen else { try? await s.stopCapture(); return }
        stream = s
        running = true
        log("streaming display \(displayID) at \(width)x\(height) \(jpeg ? "jpeg" : "h264") quality \(quality.rawValue)")
    }

    func stop() {
        generation.withLock { $0 += 1 }
        Task { await stopAsync() }
    }

    func stopAsync() async {
        running = false
        if let s = stream {
            stream = nil
            try? await s.stopCapture()
            log("capture stopped")
        }
        videoQueue.sync {
            if let session { VTCompressionSessionInvalidate(session) }
            session = nil
            refreshWork?.cancel()
            lastPixelBuffer = nil
        }
    }

    // MARK: Auto quality
    // On Auto, the data rate follows the network: it drops quickly when frames start piling up unsent, and creeps back
    // up while they go straight out. The picture gets softer on a weak network instead of stuttering. Pixel size stays
    // the same, since changing it means restarting the stream (a blink each time).
    private static let autoRange = (lo: 1_500_000, start: 7_000_000, hi: 12_000_000)
    private var autoRate = ScreenStreamer.autoRange.start
    private var netWindowStart = CACurrentMediaTime()
    private var netSlow = 0, netBusy = 0, netDropped = false, netGoodFor = 0.0

    /// Starts Auto over from the middle, for a new connection.
    func resetAutoQuality() {
        autoRate = Self.autoRange.start
        netSlow = 0; netBusy = 0; netDropped = false; netGoodFor = 0; netWindowStart = CACurrentMediaTime()
    }

    /// Called for each video frame with how many bytes are still waiting to go out, and whether this frame was dropped.
    func reportNetwork(backlog: Int, dropped: Bool) {
        guard quality == .auto, !jpegMode else { return }
        // One big frame (a keyframe) can back up the line for a moment on any network: only count it slow when it keeps happening.
        if backlog > max(200_000, autoRate / 8 / 4) { netSlow += 1 }  // over ¼ s behind
        if backlog > 120_000 { netBusy += 1 }
        netDropped = netDropped || dropped
        let now = CACurrentMediaTime(), span = now - netWindowStart
        guard span >= 1 else { return }
        let r = Self.autoRange
        var rate = autoRate
        if netDropped || netSlow >= 5 {
            rate = max(r.lo, Int(Double(autoRate) * 0.65)); netGoodFor = 0
        } else if netBusy <= 3 {
            netGoodFor += span
            if netGoodFor >= 4 { rate = min(r.hi, Int(Double(autoRate) * 1.2)); netGoodFor = 0 }
        } else { netGoodFor = 0 }
        netWindowStart = now; netSlow = 0; netBusy = 0; netDropped = false
        guard rate != autoRate else { return }
        log("auto quality: \(autoRate / 1000) → \(rate / 1000) kbps")
        autoRate = rate
        videoQueue.async { if let s = self.session { VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: rate as CFNumber) } }
    }

    /// The data rate being sent now, in bits a second.
    var bitrateNow: Int { quality == .high ? 14_000_000 : quality == .low ? 2_500_000 : quality == .normal ? 7_000_000 : autoRate }

    func requestKeyFrame() {
        videoQueue.async {
            self.forceKey = true
            self.lastAvcC = nil
            if let pb = self.lastPixelBuffer { self.encode(pb, pts: self.now()) }
        }
    }

    func setAudio(_ on: Bool) async {
        guard on != audioOn, running else { return }
        try? await start(display: displayID, quality: quality, jpeg: jpegMode, audio: on)
    }

    private func now() -> CMTime { CMTime(seconds: CACurrentMediaTime() - startTime, preferredTimescale: 1000) }

    // MARK: Encoder

    private func makeEncoder() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        guard !jpegMode else { return }
        let spec: [String: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String: true,
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true,
        ]
        var s: VTCompressionSession?
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                            codecType: kCMVideoCodecType_H264, encoderSpecification: spec as CFDictionary,
                                            imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr, let s else { onError?("The video encoder couldn't start (\(st))"); return }
        let bitrate = bitrateNow
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 60 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 3600 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 60 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s
    }

    private func encode(_ pb: CVPixelBuffer, pts: CMTime, sharpen: Bool = false) {
        guard let session else { return }
        var props: [String: Any] = [:]
        if forceKey || sharpen { props[kVTEncodeFrameOptionKey_ForceKeyFrame as String] = true }
        forceKey = false
        VTCompressionSessionEncodeFrame(session, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: props as CFDictionary, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self, status == noErr, let sample else { return }
            self.emit(sample)
        }
    }

    private func emit(_ sample: CMSampleBuffer) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        if isKey, let fmt = CMSampleBufferGetFormatDescription(sample), let avcC = Self.avcC(fmt) {
            if avcC != lastAvcC {
                lastAvcC = avcC
                let codec = String(format: "avc1.%02X%02X%02X", avcC[1], avcC[2], avcC[3])
                onConfig?(VideoConfig(codec: codec, width: width, height: height, description: avcC))
            }
        }
        guard lastAvcC != nil, let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var length = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr) == noErr,
              let ptr else { return }
        let data = Data(bytes: ptr, count: length)
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        onVideo?(data, isKey, UInt32(truncatingIfNeeded: Int64(pts.seconds * 1000)))
    }

    /// Builds the avcC box (what WebCodecs takes as `description`) from the encoder's SPS and PPS.
    static func avcC(_ fmt: CMFormatDescription) -> Data? {
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                 parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                 nalUnitHeaderLengthOut: nil) == noErr, count >= 2 else { return nil }
        var sets: [Data] = []
        for i in 0..<count {
            var p: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &p,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                     nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
            sets.append(Data(bytes: p, count: size))
        }
        let sps = sets[0]
        guard sps.count >= 4 else { return nil }
        var out = Data([1, sps[1], sps[2], sps[3], 0xFF, 0xE1])
        out.append(UInt8(sps.count >> 8)); out.append(UInt8(sps.count & 0xFF)); out.append(sps)
        let ppss = sets.dropFirst()
        out.append(UInt8(ppss.count))
        for pps in ppss { out.append(UInt8(pps.count >> 8)); out.append(UInt8(pps.count & 0xFF)); out.append(pps) }
        return out
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: handleScreen(sb)
        case .audio: handleAudio(sb)
        default: break
        }
    }

    private func handleScreen(_ sb: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw),
              status == .complete, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        lastPixelBuffer = pb
        if jpegMode {
            // Plain-image fallback for browsers without WebCodecs: fewer frames, no inter-frame compression.
            guard Date().timeIntervalSince(lastJPEGAt) > 0.08 else { scheduleRefresh(); return }
            lastJPEGAt = Date()
            sendJPEG(pb)
        } else {
            encode(pb, pts: now())
        }
        scheduleRefresh()
    }

    /// After the screen stops changing, send it once more as a high-quality keyframe, so text turns sharp.
    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let pb = self.lastPixelBuffer else { return }
            if self.jpegMode { self.sendJPEG(pb, quality: 0.85) } else { self.encode(pb, pts: self.now(), sharpen: true) }
        }
        refreshWork = work
        videoQueue.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func sendJPEG(_ pb: CVPixelBuffer, quality q: Double = 0.6) {
        let img = CIImage(cvPixelBuffer: pb)
        guard let data = ci.jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: q]) else { return }
        onVideo?(data, true, UInt32(truncatingIfNeeded: Int64((CACurrentMediaTime() - startTime) * 1000)))
    }

    // MARK: Audio

    private var resampleCarry: Float = 0
    private var haveCarry = false

    /// 48 kHz float stereo in, 24 kHz 16-bit mono out (about 384 kbit/s): plenty for videos and calls.
    private func handleAudio(_ sb: CMSampleBuffer) {
        guard audioOn, let onAudio else { return }
        // The Mac's sound arrives as separate left and right buffers, so the list needs room for both.
        let abl = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(abl.unsafeMutablePointer) }
        var blockOut: CMBlockBuffer?
        let st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb, bufferListSizeNeededOut: nil, bufferListOut: abl.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: 2),
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &blockOut)
        guard st == noErr else { log("sound: couldn't read a buffer (\(st))"); return }
        let buffers = abl
        guard let first = buffers.first, let p0 = first.mData?.assumingMemoryBound(to: Float.self) else { return }
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        let p1 = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        var mono = [Float](repeating: 0, count: frames)
        for i in 0..<frames { mono[i] = p1 != nil ? (p0[i] + p1![i]) * 0.5 : p0[i] }
        var all = haveCarry ? [resampleCarry] + mono : mono
        haveCarry = all.count % 2 == 1
        if haveCarry { resampleCarry = all.removeLast() }
        var out = Data(count: all.count) // count/2 samples * 2 bytes
        out.withUnsafeMutableBytes { raw in
            let o = raw.bindMemory(to: Int16.self)
            for i in 0..<(all.count / 2) {
                let v = (all[2 * i] + all[2 * i + 1]) * 0.5
                o[i] = Int16(max(-1, min(1, v)) * 32767).littleEndian
            }
        }
        onAudio(out)
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("capture stopped:", error.localizedDescription)
        running = false
        onError?(error.localizedDescription)
    }
}


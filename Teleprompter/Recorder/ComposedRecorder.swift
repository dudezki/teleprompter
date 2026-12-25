import AVFoundation

enum CaptureEvent: Sendable {
    case started
    case finished(URL, storageFull: Bool)
    case failed(String)
    case interrupted
    case resumed
    /// Whether the face filter has a face to work on.
    case faceFound(Bool)
}

/// Draws the chosen background and face filter into every frame, then shows and records that same picture.
/// A frame that can't be processed is skipped, so the real room never shows by accident.
/// All state is confined to `queue`. Sound arrives on its own queue, so slow picture work can't make the microphone drop any.
final class ComposedRecorder: NSObject, @unchecked Sendable {
    let video = AVCaptureVideoDataOutput()
    let audio = AVCaptureAudioDataOutput()

    private let queue = DispatchQueue(label: "composed-recorder")
    private let audioQueue = DispatchQueue(label: "composed-recorder-audio", qos: .userInitiated)
    private let send: @Sendable (CaptureEvent) -> Void
    private let compositor = BackgroundCompositor()
    private var look: Look?
    private var reportedFace = true
    private var renderer: AVSampleBufferVideoRenderer?

    private var requestedURL: URL?
    private var frameFormat: CMFormatDescription?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var frameCount = 0
    private var sound = SoundTrack()

    private static let reservedStorage: Int64 = 200_000_000

    init(send: @escaping @Sendable (CaptureEvent) -> Void) {
        self.send = send
        super.init()
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        video.setSampleBufferDelegate(self, queue: queue)
        audio.setSampleBufferDelegate(self, queue: audioQueue)
    }

    func setLook(_ look: Look) { queue.async { self.look = look } }

    func show(on renderer: AVSampleBufferVideoRenderer) {
        nonisolated(unsafe) let renderer = renderer
        queue.async { self.renderer = renderer }
    }

    /// Recording begins with the next video frame.
    func start(to url: URL) {
        queue.async {
            self.requestedURL = url
            // Getting the file ready now avoids a skip in the first moments.
            if let format = self.frameFormat { self.openFile(format) }
        }
    }

    /// Does nothing when no recording is in progress.
    func finish() { queue.async { self.finish(storageFull: false) } }

    // MARK: Frames

    func receive(video sample: CMSampleBuffer) {
        guard let look, let frame = sample.imageBuffer,
              let picture = compositor.compose(frame, look: look),
              let composed = Self.sample(picture, at: sample.presentationTimeStamp) else { return }
        show(composed)
        if compositor.hasFace != reportedFace {
            reportedFace = compositor.hasFace
            send(.faceFound(reportedFace))
        }

        // Turning the phone changes the frame size.
        frameFormat = composed.formatDescription
        if writer == nil, requestedURL != nil, let frameFormat { openFile(frameFormat) }
        guard let writer, writer.status == .writing else { return finishIfBroken() }
        if frameCount == 0 {
            writer.startSession(atSourceTime: composed.presentationTimeStamp)
            send(.started)
        }
        frameCount += 1
        if videoInput?.isReadyForMoreMediaData == true { videoInput?.append(composed) }
        writeSound()
        if frameCount.isMultiple(of: 300), !Self.hasStorage(at: writer.outputURL) { finish(storageFull: true) }
    }

    func receive(audio sample: CMSampleBuffer) {
        nonisolated(unsafe) let sample = sample
        queue.async {
            guard self.writer?.status == .writing, self.frameCount > 0 else { return }
            self.sound.add(sample)
            self.writeSound()
        }
    }

    /// What the file can't take yet waits for the next turn. Dropping it would make all later sound play early.
    private func writeSound() {
        guard let audioInput else { return }
        while audioInput.isReadyForMoreMediaData, writer?.status == .writing, let sample = sound.next() { audioInput.append(sample) }
    }

    private func show(_ sample: CMSampleBuffer) {
        guard let renderer else { return }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        if renderer.isReadyForMoreMediaData { renderer.enqueue(sample) }
    }

    private static func sample(_ picture: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer? {
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample, let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(list) > 0 {
            let attachments = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(attachments, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    // MARK: File

    private func openFile(_ format: CMFormatDescription) {
        guard writer == nil, let url = requestedURL else { return }
        requestedURL = nil
        do {
            guard Self.hasStorage(at: url) else { throw AVError(.diskFull) }
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            // Written in pieces, so a crash loses seconds and not the whole take.
            writer.movieFragmentInterval = CMTime(value: 10, timescale: 1)

            let size = format.dimensions
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width) * Int(size.height) * 6],
            ], sourceFormatHint: format)
            videoInput.expectsMediaDataInRealTime = true
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000,
            ])
            audioInput.expectsMediaDataInRealTime = true

            guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw AVError(.unknown) }
            writer.add(videoInput)
            writer.add(audioInput)
            guard writer.startWriting() else { throw writer.error ?? AVError(.unknown) }
            self.writer = writer
            self.videoInput = videoInput
            self.audioInput = audioInput
            frameCount = 0
            sound = SoundTrack()
        } catch {
            try? FileManager.default.removeItem(at: url)
            send(.failed((error as? AVError)?.code == .diskFull
                ? "Your iPhone is out of storage. Free up space and try again."
                : "The recording couldn’t start. Try again."))
        }
    }

    private func finishIfBroken() {
        if writer != nil { finish(storageFull: false) }
    }

    private func finish(storageFull: Bool) {
        if requestedURL != nil || (writer != nil && frameCount == 0) {
            requestedURL = nil
            writer?.cancelWriting()
            writer = nil
            send(.failed("The camera didn’t deliver any video. Try again."))
            return
        }
        guard let writer else { return }
        defer { self.writer = nil }
        let url = writer.outputURL
        let isFull = storageFull || (writer.error as? AVError)?.code == .diskFull
        if writer.status == .writing {
            videoInput?.markAsFinished()
            let deadline = Date.now.addingTimeInterval(1)
            writeSound()
            while !sound.isEmpty, writer.status == .writing, Date.now < deadline {
                usleep(2_000)
                writeSound()
            }
            audioInput?.markAsFinished()
            writer.finishWriting { [send] in Self.report(url, storageFull: isFull, send: send) }
        } else {
            Self.report(url, storageFull: isFull, send: send)
        }
    }

    /// Keeps whatever can be played, even when writing ended with an error.
    private static func report(_ url: URL, storageFull: Bool, send: @escaping @Sendable (CaptureEvent) -> Void) {
        Task {
            if (try? await AVURLAsset(url: url).load(.isPlayable)) == true {
                send(.finished(url, storageFull: storageFull))
            } else {
                try? FileManager.default.removeItem(at: url)
                send(.failed(storageFull
                    ? "Your iPhone is out of storage. Free up space and try again."
                    : "The recording stopped and couldn’t be kept. Try again."))
            }
        }
    }

    private static func hasStorage(at url: URL) -> Bool {
        let values = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return (values?.volumeAvailableCapacityForImportantUsage ?? .max) > reservedStorage
    }
}

extension ComposedRecorder: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === video { receive(video: sample) } else { receive(audio: sample) }
    }
}

/// Sound waiting to be written. A movie file plays its sound back to back whatever the timestamps say,
/// so a missing piece is replaced with silence to keep the voice with the lips.
struct SoundTrack {
    /// Shorter gaps are rounding or the microphone's clock, and can't be noticed.
    static let tolerance = CMTime(value: 20, timescale: 1_000)

    private var waiting: [CMSampleBuffer] = []
    private var end = CMTime.invalid

    var isEmpty: Bool { waiting.isEmpty }

    mutating func add(_ sample: CMSampleBuffer) {
        guard sample.numSamples > 0 else { return }
        if end.isValid {
            let gap = sample.presentationTimeStamp - end
            if gap > Self.tolerance, let silence = Self.silence(like: sample, from: end, lasting: gap) {
                waiting.append(silence)
                end = end + silence.duration
            }
        } else {
            end = sample.presentationTimeStamp
        }
        waiting.append(sample)
        // Counting what is written, not the timestamps, also catches many tiny gaps.
        end = end + sample.duration
    }

    mutating func next() -> CMSampleBuffer? { waiting.isEmpty ? nil : waiting.removeFirst() }

    private static func silence(like sample: CMSampleBuffer, from start: CMTime, lasting gap: CMTime) -> CMSampleBuffer? {
        guard let format = sample.formatDescription, let description = format.audioStreamBasicDescription,
              description.mFormatID == kAudioFormatLinearPCM, description.mSampleRate > 0 else { return nil }
        let count = Int((gap.seconds * description.mSampleRate).rounded())
        let channels = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? 1 : Int(description.mChannelsPerFrame)
        let size = count * Int(description.mBytesPerFrame) * channels
        var data: CMBlockBuffer?
        guard count > 0,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: size,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &data) == noErr,
              let data, CMBlockBufferFillDataBytes(with: 0, blockBuffer: data, offsetIntoDestination: 0, dataLength: size) == noErr
        else { return nil }
        var silence: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data, formatDescription: format,
                                                             sampleCount: count, presentationTimeStamp: start,
                                                             packetDescriptions: nil, sampleBufferOut: &silence)
        return silence
    }
}

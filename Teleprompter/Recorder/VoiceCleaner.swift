import AudioToolbox
import AVFoundation

/// Lowers room noise and brings the voice to a standard loudness, on the device.
/// The picture is copied as it is. Audio is streamed, so long takes don't fill the memory.
nonisolated enum VoiceCleaner {
    enum Failure: Error { case noAudio, cannotRead, cannotRender, cannotWrite }

    static let targetLoudness = -16.0
    /// Beyond this a take is mostly noise, and more gain would only make it louder.
    static let maxGain = 24.0
    /// A little of the room is kept, because a voice in total silence sounds artificial.
    private static let isolation: Float = 90

    /// Replaces the video with the cleaned one. The original stays untouched if anything fails.
    static func clean(_ url: URL) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let raw = folder.appending(path: "raw.caf")
        let isolated = folder.appending(path: "isolated.caf")
        let result = folder.appending(path: "result.mov")

        let start = try await extractAudio(from: url, to: raw)
        var voice = isolated
        do { try isolateVoice(from: raw, to: isolated) } catch { voice = raw }
        let gain = try gain(forLoudness: loudness(of: voice))
        try await write(video: url, voice: voice, startingAt: start, gain: gain, to: result)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: result)
    }

    static func gain(forLoudness loudness: Double) -> Float {
        guard loudness > -60 else { return 1 }
        return Float(pow(10, min(maxGain, targetLoudness - loudness) / 20))
    }

    /// Leaves normal levels alone and rounds off peaks, so nothing crackles.
    static func limit(_ sample: Float) -> Float {
        let knee: Float = 0.6, room: Float = 0.28
        let size = abs(sample)
        return size <= knee ? sample : (knee + room * tanh((size - knee) / room)) * (sample < 0 ? -1 : 1)
    }

    // MARK: Steps

    private static func extractAudio(from url: URL, to file: URL) async throws -> CMTime {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) else { throw Failure.noAudio }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
        reader.add(output)
        guard reader.startReading() else { throw Failure.cannotRead }
        let destination = try AVAudioFile(forWriting: file, settings: format.settings)
        var start: CMTime?
        while let sample = output.copyNextSampleBuffer() {
            let count = AVAudioFrameCount(sample.numSamples)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { continue }
            if start == nil { start = sample.presentationTimeStamp }
            buffer.frameLength = count
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList) == noErr else { throw Failure.cannotRead }
            try destination.write(from: buffer)
        }
        guard reader.status == .completed, let start else { throw Failure.cannotRead }
        return start
    }

    private static func isolateVoice(from source: URL, to file: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let effect = AVAudioUnitEffect(audioComponentDescription: .init(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        engine.attach(player)
        engine.attach(effect)
        engine.connect(player, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        let block: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
        AudioUnitSetParameter(effect.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent),
                              kAudioUnitScope_Global, 0, isolation, 0)
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(input, at: nil)
        player.play()

        // The effect answers late; dropping that much keeps the voice in sync with the lips.
        var late = AVAudioFramePosition((effect.auAudioUnit.latency * format.sampleRate).rounded())
        let output = try AVAudioFile(forWriting: file, settings: format.settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else { throw Failure.cannotRender }
        while output.length < input.length {
            let wanted = late > 0 ? min(late, AVAudioFramePosition(block)) : min(input.length - output.length, AVAudioFramePosition(block))
            guard try engine.renderOffline(AVAudioFrameCount(wanted), to: buffer) == .success,
                  buffer.frameLength > 0 else { throw Failure.cannotRender }
            if late > 0 { late -= AVAudioFramePosition(buffer.frameLength) } else { try output.write(from: buffer) }
        }
    }

    /// Integrated loudness in LUFS (ITU-R BS.1770), which ignores the pauses between sentences.
    static func loudness(of file: URL) throws -> Double {
        let input = try AVAudioFile(forReading: file)
        // The standard's two filters for 48 kHz.
        var shelf = Biquad(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285, a1: -1.69065929318241, a2: 0.73248077421585)
        var highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: -1.99004745483398, a2: 0.99007225036621)
        let step: AVAudioFrameCount = 4_800
        guard input.processingFormat.sampleRate == 48_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: step) else { throw Failure.cannotRead }
        var steps: [Double] = []
        while input.framePosition < input.length {
            try input.read(into: buffer, frameCount: step)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            var energy = 0.0
            for index in 0..<Int(buffer.frameLength) {
                let value = highPass.next(shelf.next(Double(samples[index])))
                energy += value * value
            }
            steps.append(energy / Double(buffer.frameLength))
        }
        // Blocks of 0.4 s that start every 0.1 s.
        let blocks = steps.count < 4 ? steps : (0...(steps.count - 4)).map { steps[$0..<($0 + 4)].reduce(0, +) / 4 }
        func level(_ energy: Double) -> Double { -0.691 + 10 * log10(max(energy, 1e-12)) }
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
        let audible = blocks.filter { level($0) > -70 }
        let threshold = level(mean(audible)) - 10
        return level(mean(audible.filter { level($0) > threshold }))
    }

    private static func write(video url: URL, voice: URL, startingAt start: CMTime, gain: Float, to result: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.cannotRead }
        let (format, transform) = try await track.load(.formatDescriptions, .preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        let pictures = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        pictures.alwaysCopiesSampleData = false
        reader.add(pictures)

        let writer = try AVAssetWriter(outputURL: result, fileType: .mov)
        writer.metadata = try await asset.load(.metadata)
        // Each input is only used by its own feed until both are done.
        nonisolated(unsafe) let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format.first)
        videoInput.transform = transform
        nonisolated(unsafe) let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000,
        ])
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw Failure.cannotWrite }
        writer.add(videoInput)
        writer.add(audioInput)
        guard reader.startReading(), writer.startWriting() else { throw Failure.cannotWrite }
        writer.startSession(atSourceTime: .zero)

        let sound = try VoiceSource(file: voice, start: start, gain: gain)
        async let videoDone: Void = feed(videoInput) { pictures.copyNextSampleBuffer() }
        async let audioDone: Void = feed(audioInput) { sound.next() }
        _ = await (videoDone, audioDone)

        guard reader.status == .completed, !sound.failed, writer.status == .writing else {
            writer.cancelWriting()
            throw Failure.cannotWrite
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.cannotWrite }
    }

    private static func feed(_ input: AVAssetWriterInput, next: @escaping () -> CMSampleBuffer?) async {
        nonisolated(unsafe) let input = input
        nonisolated(unsafe) let next = next
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            nonisolated(unsafe) var isDone = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "voice-cleaner")) {
                while !isDone, input.isReadyForMoreMediaData {
                    if let sample = next(), input.append(sample) { continue }
                    isDone = true
                    input.markAsFinished()
                    done.resume()
                }
            }
        }
    }

    fileprivate static var pcm: [String: Any] { [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ] }
}

/// Reads the voice in pieces, with the volume applied. Used from one queue.
private nonisolated final class VoiceSource {
    private let file: AVAudioFile
    private let start: CMTime
    private let gain: Float
    private(set) var failed = false

    init(file: URL, start: CMTime, gain: Float) throws {
        self.file = try AVAudioFile(forReading: file)
        self.start = start
        self.gain = gain
    }

    func next() -> CMSampleBuffer? {
        guard file.framePosition < file.length else { return nil }
        let position = file.framePosition
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096),
              (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else {
            failed = true
            return nil
        }
        for index in 0..<Int(buffer.frameLength) { samples[index] = VoiceCleaner.limit(samples[index] * gain) }

        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: start + CMTime(value: position, timescale: 48_000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                                   formatDescription: buffer.format.formatDescription, sampleCount: CMItemCount(buffer.frameLength),
                                   sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
                                   sampleSizeArray: nil, sampleBufferOut: &sample) == noErr,
              let sample,
              CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                             flags: 0, bufferList: buffer.audioBufferList) == noErr else {
            failed = true
            return nil
        }
        return sample
    }
}

private nonisolated struct Biquad {
    let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        (self.b0, self.b1, self.b2, self.a1, self.a2) = (b0, b1, b2, a1, a2)
    }

    mutating func next(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

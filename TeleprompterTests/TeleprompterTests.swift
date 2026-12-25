import AVFoundation
import CoreImage
import Foundation
import Testing
import UIKit
@testable import Teleprompter

struct ReadingTimeTests {
    @Test func countsWords() {
        #expect(ReadingTime.wordCount("") == 0)
        #expect(ReadingTime.wordCount("Hi, I'm glad\n\nyou're here.") == 5)
    }

    @Test func formatsLabels() {
        #expect(ReadingTime.seconds(words: 214, wordsPerMinute: 140) == 92)
        #expect(ReadingTime.label(seconds: 92) == "1 min 32 s")
        #expect(ReadingTime.label(seconds: 120) == "2 min")
        #expect(ReadingTime.label(seconds: 45) == "45 s")
        #expect(ReadingTime.clock(725.9) == "12:05")
        #expect(ReadingTime.clock(.nan) == "0:00")
    }
}

struct PrompterScrollTests {
    let start = Date(timeIntervalSinceReferenceDate: 0)

    private func scroll(words: Int = 140) -> PrompterScroll {
        var scroll = PrompterScroll()
        scroll.setSpeed(wordsPerMinute: 140, words: words, at: start)
        return scroll
    }

    @Test func finishesInTheReadingTimeAndStopsAtTheEnd() {
        var scroll = scroll()
        scroll.start(at: start)
        #expect(abs(scroll.progress(at: start + 30) - 0.5) < 0.0001)
        #expect(scroll.progress(at: start + 500) == 1)
    }

    @Test func pauseHoldsPosition() {
        var scroll = scroll()
        scroll.start(at: start)
        scroll.pause(at: start + 15)
        #expect(abs(scroll.progress(at: start + 100) - 0.25) < 0.0001)
        scroll.start(at: start + 100)
        #expect(abs(scroll.progress(at: start + 115) - 0.5) < 0.0001)
    }

    @Test func changingSpeedDoesNotJump() {
        var scroll = scroll()
        scroll.start(at: start)
        scroll.setSpeed(wordsPerMinute: 70, words: 140, at: start + 30)
        #expect(abs(scroll.progress(at: start + 30) - 0.5) < 0.0001)
        #expect(abs(scroll.progress(at: start + 60) - 0.75) < 0.0001)
    }

    @Test func staysInRange() {
        var scroll = scroll()
        scroll.move(to: 4)
        #expect(scroll.progress(at: start) == 1)
        scroll.move(to: -1)
        #expect(scroll.progress(at: start) == 0)
        #expect(PrompterScroll().progress(at: start) == 0)
    }
}

struct BackgroundTests {
    @Test func photoCoversTheFrameWithoutStretching() {
        let photo = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        for area in [CGRect(x: 0, y: 0, width: 1080, height: 1920), CGRect(x: 0, y: 0, width: 1920, height: 1080)] {
            #expect(BackgroundCompositor.fill(photo, in: area).extent == area)
            #expect(BackgroundCompositor.studio(.gray, in: area).extent == area)
        }
    }

    @Test func savedPhotoIsReducedAndCanBeReadBack() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let large = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 4000, height: 3000))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let data = try #require(CIContext().jpegRepresentation(of: large, colorSpace: space))
        let saved = try BackgroundPhoto.save(data, to: file)
        #expect(saved.width == 2560 && saved.height == 1920)
        #expect(BackgroundPhoto.load(from: file)?.width == 2560)
        #expect(throws: (any Error).self) { try BackgroundPhoto.save(Data([1, 2, 3]), to: file) }
    }

    @Test func unknownColorFallsBackToTheFirst() {
        #expect(BackgroundColor.with(id: 2).name == "Navy")
        #expect(BackgroundColor.with(id: 99).id == 0)
    }
}

struct ScrollMapTests {
    /// Four words, then one, then a blank line, then five.
    let map = ScrollMap(lines: [(0, 0), (4, 30), (5, 90)], words: 10, height: 120)

    @Test func eachLineReachesTheReadingLineWithItsFirstWord() {
        #expect(abs(map.offset(at: 0) - 0) < 0.001)
        #expect(abs(map.offset(at: 0.2) - 15) < 0.001)
        #expect(abs(map.offset(at: 0.4) - 30) < 0.001)
        #expect(abs(map.offset(at: 0.5) - 90) < 0.001)
        #expect(abs(map.offset(at: 1) - 120) < 0.001)
    }

    @Test func draggingAndScrollingAgree() {
        for value in stride(from: 0.0, through: 1, by: 0.05) {
            #expect(abs(map.progress(at: map.offset(at: value)) - value) < 0.001)
        }
        #expect(map.progress(at: -50) == 0)
        #expect(map.progress(at: 500) == 1)
        #expect(ScrollMap().offset(at: 0.5) == 0)
    }
}

struct TakeTests {
    @Test func onlyUnsavedTakesComeBack() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = Take(url: folder.appending(path: "a.mov"))
        let unsaved = Take(url: folder.appending(path: "b.mov"))
        try Data([1]).write(to: saved.url)
        try Data([1]).write(to: unsaved.url)
        saved.markSaved()

        #expect(Take.unfinished(in: folder)?.url.lastPathComponent == "b.mov")
        unsaved.delete()
        #expect(Take.unfinished(in: folder) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

struct VoiceCleanerTests {
    @Test func gainReachesTheTargetWithinLimits() {
        #expect(abs(VoiceCleaner.gain(forLoudness: -16) - 1) < 0.001)
        #expect(abs(VoiceCleaner.gain(forLoudness: -36) - 10) < 0.001)
        #expect(VoiceCleaner.gain(forLoudness: -10) < 1)
        #expect(VoiceCleaner.gain(forLoudness: -55) < 16)
        #expect(VoiceCleaner.gain(forLoudness: -120) == 1)
    }

    @Test func limiterKeepsNormalLevelsAndNeverClips() {
        #expect(VoiceCleaner.limit(0.5) == 0.5)
        #expect(VoiceCleaner.limit(-0.5) == -0.5)
        #expect(VoiceCleaner.limit(9) < 0.9)
        #expect(VoiceCleaner.limit(-9) > -0.9)
        #expect(VoiceCleaner.limit(0.8) > VoiceCleaner.limit(0.7))
    }

    /// The standard's reference: a full-scale 997 Hz tone in one channel measures -3.01 LUFS.
    @Test func measuresLoudnessLikeTheStandard() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        do {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 144_000))
            buffer.frameLength = 144_000
            for index in 0..<144_000 {
                buffer.floatChannelData![0][index] = 0.1 * Float(sin(2 * Double.pi * 997 * Double(index) / 48_000))
            }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        #expect(abs(try VoiceCleaner.loudness(of: url) - -23.01) < 0.1)
    }

    @Test func failureLeavesTheRecordingUntouched() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3]).write(to: url)
        await #expect(throws: (any Error).self) { try await VoiceCleaner.clean(url) }
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
    }
}

@MainActor
struct ScrollZoneTests {
    @Test func holdingStopsTheScriptAndSlidingMovesIt() {
        let text = String(repeating: "word ", count: 300)
        let model = RecorderModel(script: text)
        model.scroll.setSpeed(wordsPerMinute: 140, words: model.words, at: .now)
        let prompter = PrompterTextView.Coordinator(model: model)
        defer { prompter.stop() }
        let view = PrompterUITextView(usingTextLayoutManager: false)
        view.frame = CGRect(x: 0, y: 0, width: 240, height: 200)
        view.show(text, size: 28, isCentered: false)
        view.layoutIfNeeded()
        prompter.attach(to: view)
        model.scroll.start(at: .now)

        #expect(prompter.hold())
        #expect(!prompter.hold(), "A second finger must not take over")
        #expect(!model.scroll.isRunning)
        prompter.drag(by: 100)
        #expect(view.contentOffset.y == 100)
        prompter.letGo(velocity: 0)
        #expect(abs(model.scroll.progress(at: .now) - view.currentProgress) < 0.0001)
        #expect(model.scroll.progress(at: .now) > 0)

        #expect(prompter.hold())
        prompter.drag(by: -5000)
        #expect(view.contentOffset.y == 0)
        prompter.letGo(velocity: 0)
    }
}

struct FaceFilterTests {
    private func face(shiftedBy shift: CGFloat = 0) throws -> Face {
        func ring(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ count: Int = 8) -> [CGPoint] {
            (0..<count).map { let turn = CGFloat($0) / CGFloat(count) * 2 * .pi; return CGPoint(x: x + shift + cos(turn) * width, y: y + sin(turn) * height) }
        }
        // The contour runs from one temple, round the chin, to the other.
        let contour = (0...16).map { let turn = .pi + CGFloat($0) / 16 * .pi; return CGPoint(x: 500 + shift + cos(turn) * 200, y: 1000 + sin(turn) * 260) }
        return try #require(Face(parts: [contour, ring(500, 840, 70, 30), ring(500, 840, 50, 10), ring(420, 1000, 30, 12), ring(580, 1000, 30, 12),
                                         ring(420, 1050, 45, 8), ring(580, 1050, 45, 8), ring(500, 920, 40, 40)]))
    }

    private func brightness(_ image: CIImage?, x: CGFloat, y: CGFloat) throws -> Double {
        var pixel = [Float](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(try #require(image), toBitmap: &pixel, rowBytes: 16,
            bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return Double(pixel[0])
    }

    @Test func masksCoverSkinAndLipsOnly() throws {
        let face = try face()
        let skin = face.skinMask(in: face.skinArea.integral)
        #expect(try brightness(skin, x: 370, y: 920) > 0.9, "Cheek")
        #expect(try brightness(skin, x: 500, y: 1100) > 0.9, "Forehead")
        #expect(try brightness(skin, x: 420, y: 1000) < 0.1, "Eye")
        #expect(try brightness(skin, x: 500, y: 840) < 0.1, "Mouth")
        let lips = face.lipMask(in: face.lipArea.integral)
        #expect(try brightness(lips, x: 500, y: 860) > 0.8, "Upper lip")
        #expect(try brightness(lips, x: 500, y: 840) < 0.2, "Teeth")
    }

    @Test func smallShakesAreCalmedAndMovementIsFollowed() throws {
        let last = try face()
        let calm = try face(shiftedBy: 1).steadied(from: last)
        #expect(abs(calm.parts[0][0].x - last.parts[0][0].x) < 0.5)
        let moved = try face(shiftedBy: 40)
        #expect(abs(moved.steadied(from: last).parts[0][0].x - moved.parts[0][0].x) < 0.001)
    }

    @Test(arguments: [(0.35, 0.22, 0.16), (0.62, 0.45, 0.36), (0.93, 0.78, 0.68)])
    func anySkinToneMatchesItselfButNotHairOrBlue(red: Double, green: Double, blue: Double) {
        let luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let tone = SkinTone(luma: luma, blue: (blue - luma) / 1.8556, red: (red - luma) / 1.5748)
        #expect(tone.match(red: red, green: green, blue: blue) > 0.99)
        #expect(tone.match(red: red * 0.3, green: green * 0.3, blue: blue * 0.3) < 0.01)
        #expect(tone.match(red: blue, green: green, blue: red + 0.2) < 0.1)
    }

    @Test func pictureWithoutAFaceIsLeftAlone() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &buffer)
        let frame = try #require(buffer)
        #expect(BackgroundCompositor().compose(frame, look: Look()) === frame)
        let picture = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let retoucher = FaceRetoucher()
        for _ in 0..<20 { #expect(retoucher.retouch(picture, frame: frame, filter: FaceFilter(skin: 1, lips: 1)) === picture) }
        #expect(!retoucher.hasFace)
    }
}

struct SoundSyncTests {
    private static let rate = 48_000

    /// A short beep half-way through every second.
    private static func sound(at position: Int, format: AVAudioFormat) throws -> CMSampleBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_024))
        buffer.frameLength = 1_024
        for index in 0..<1_024 {
            let time = (position + index) % rate
            buffer.floatChannelData![0][index] = (24_000..<28_800).contains(time) ? 0.4 * Float(sin(Double(time) * 0.0576)) : 0
        }
        // The camera's clock doesn't start at zero.
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: CMTime(value: Int64(position + 100 * rate), timescale: 48_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                             formatDescription: format.formatDescription, sampleCount: 1_024, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                             sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        let result = try #require(sample)
        CMSampleBufferSetDataBufferFromAudioBufferList(result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                       flags: 0, bufferList: buffer.audioBufferList)
        return result
    }

    private static func picture(_ frame: Int) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 320, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let image = try #require(buffer)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(frame + 3_000), timescale: 30), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: try CMVideoFormatDescription(imageBuffer: image),
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return try #require(sample)
    }

    private static func beeps(in url: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.startReading()
        var found: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0, let data = sample.dataBuffer else { continue }
            var values = [Float](repeating: 0, count: sample.numSamples)
            CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: values.count * 4, destination: &values)
            for (index, value) in values.enumerated() where abs(value) > 0.15 {
                let time = sample.presentationTimeStamp.seconds + Double(index) / Double(rate)
                if time - (found.last ?? -1) > 0.5 { found.append(time) }
            }
        }
        return found
    }

    /// A busy phone can lose a piece of sound. Everything after it must still match the picture.
    @Test(arguments: [0.0..<0.0, 2.0..<2.25]) func soundStaysWithThePicture(missing: Range<Double>) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let (events, events_) = AsyncStream.makeStream(of: CaptureEvent.self)
        let recorder = ComposedRecorder { events_.yield($0) }
        let queue = try #require(recorder.video.sampleBufferCallbackQueue)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(Self.rate), channels: 1))
        recorder.setLook(Look())
        recorder.start(to: url)
        var frame = 0
        for position in stride(from: 0, to: 4 * Self.rate, by: 1_024) {
            let time = Double(position) / Double(Self.rate)
            while Double(frame) / 30 <= time {
                let picture = try Self.picture(frame)
                queue.sync { recorder.receive(video: picture) }
                frame += 1
            }
            if !missing.contains(time) {
                let sound = try Self.sound(at: position, format: format)
                queue.sync { recorder.receive(audio: sound) }
            }
            // Close to the pace of a camera, which the encoder expects.
            try await Task.sleep(for: .milliseconds(8))
        }
        recorder.finish()
        for await event in events {
            if case .failed(let message) = event { Issue.record("\(message)"); break }
            if case .finished = event { break }
        }
        let beeps = try await Self.beeps(in: url)
        #expect(beeps.count == 4)
        for (beep, expected) in zip(beeps, [0.5, 1.5, 2.5, 3.5]) { #expect(abs(beep - expected) < 0.03, "\(beeps)") }
    }
}

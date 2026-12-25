#if targetEnvironment(simulator)
import AVFoundation
import SwiftUI

/// The Simulator has no camera. This stand-in lets the whole flow run there.
/// It is never compiled into a build for a real iPhone.
struct SimulatedCamera: View {
    let background: BackgroundStyle
    let blur: Double
    let color: BackgroundColor
    let photo: CGImage?

    var body: some View {
        GeometryReader { proxy in
            let unit = min(proxy.size.width, proxy.size.height)
            Color(white: 0.27)
            if background == .plain { color.color }
            if background == .photo, let photo {
                Color.clear.overlay { Image(decorative: photo, scale: 1).resizable().scaledToFill() }.clipped()
            }
            if background == .off || background == .blur { Group {
                Rectangle().fill(Color(white: 0.5)).frame(width: unit * 0.28, height: unit * 0.5)
                    .position(x: proxy.size.width * 0.1, y: proxy.size.height * 0.52)
                Rectangle().fill(Color(white: 0.16)).frame(width: unit * 0.24, height: unit * 0.7)
                    .position(x: proxy.size.width * 0.92, y: proxy.size.height * 0.56)
            }
            .blur(radius: background == .blur ? 40 * blur : 0) }
            VStack(spacing: unit * 0.04) {
                Capsule().fill(Color(white: 0.53)).frame(width: unit * 0.3, height: unit * 0.38)
                UnevenRoundedRectangle(topLeadingRadius: unit * 0.3, topTrailingRadius: unit * 0.3)
                    .fill(Color(white: 0.37)).frame(width: unit * 0.7)
            }
            .padding(.top, proxy.size.height * (proxy.size.width > proxy.size.height ? 0.2 : 0.46))
            .frame(maxWidth: .infinity)
        }
        .accessibilityHidden(true)
    }

    /// Writes a three-second gray clip.
    static func makeClip() async throws -> URL {
        let url = try Take.newURL()
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 720, AVVideoHeightKey: 1280,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 720, 1280, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { throw CaptureEngine.Failure.cannotConfigure }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 0x66, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for frame in 0...100 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }
}
#endif

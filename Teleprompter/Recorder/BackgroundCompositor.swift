import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// What to draw behind the person.
nonisolated enum Backdrop: @unchecked Sendable {
    /// 0 is barely blurred and 1 hides the room.
    case blur(Double)
    case plain(CIColor)
    /// `CIImage` never changes once made, so it can be shared.
    case photo(CIImage)
}

/// Everything that is drawn into the camera's picture.
nonisolated struct Look: Sendable {
    var backdrop: Backdrop?
    var face = FaceFilter()
}

/// Retouches the face, then cuts the person out of each camera frame and draws a new background behind them.
/// Everything runs on the device. Use one instance from one queue: it follows the person over time.
nonisolated final class BackgroundCompositor {
    private let request = VNGeneratePersonSegmentationRequest()
    private let retoucher = FaceRetoucher()
    private let handler = VNSequenceRequestHandler()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    init() {
        // The accurate level is too slow for live video.
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    /// False when the face filter is on but there is no face to use it on.
    var hasFace: Bool { retoucher.hasFace }

    /// `frame` must be upright. Returns nil when it can't be processed.
    func compose(_ frame: CVPixelBuffer, look: Look) -> CVPixelBuffer? {
        if !look.face.isOn { retoucher.reset() }
        let requests: [VNRequest] = (look.face.isOn ? [retoucher.request] : []) + (look.backdrop == nil ? [] : [request])
        if requests.isEmpty { return frame }
        guard (try? handler.perform(requests, on: frame)) != nil,
              let result = makeBuffer(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame)) else { return nil }
        var picture = CIImage(cvPixelBuffer: frame)
        let area = picture.extent, colors = picture.colorSpace
        if look.face.isOn { picture = retoucher.retouch(picture, frame: frame, filter: look.face) }
        if let backdrop = look.backdrop {
            guard let cutout = request.results?.first?.pixelBuffer, let placed = place(picture, cutout: cutout, over: backdrop) else { return nil }
            picture = placed
        }
        // Going out the way it came in keeps the camera's own colors.
        CVBufferPropagateAttachments(frame, result)
        context.render(picture, to: result, bounds: area, colorSpace: colors)
        return result
    }

    private func place(_ picture: CIImage, cutout: CVPixelBuffer, over backdrop: Backdrop) -> CIImage? {
        let area = picture.extent
        let small = CIImage(cvPixelBuffer: cutout, options: [.colorSpace: NSNull()])
        // Pulling the soft edge inward keeps a fringe of the real room out of the picture.
        let tighten = CIFilter.colorPolynomial()
        tighten.inputImage = small
        let edge = CIVector(x: -0.45, y: 1.6, z: 0, w: 0)
        (tighten.redCoefficients, tighten.greenCoefficients, tighten.blueCoefficients) = (edge, edge, edge)
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = tighten.outputImage
        guard let tight = clamp.outputImage else { return nil }
        let mask = tight
            .transformed(by: .init(scaleX: area.width / small.extent.width, y: area.height / small.extent.height))

        let blend = CIFilter.blendWithMask()
        blend.inputImage = picture
        blend.maskImage = mask
        blend.backgroundImage = background(backdrop, picture: picture, mask: mask)
        return blend.outputImage?.cropped(to: area)
    }

    private func background(_ backdrop: Backdrop, picture: CIImage, mask: CIImage) -> CIImage {
        let area = picture.extent
        switch backdrop {
        case let .blur(strength): return blurredRoom(picture, mask: mask, strength: strength)
        case let .plain(color): return Self.studio(color, in: area)
        case let .photo(photo): return Self.fill(photo, in: area)
        }
    }

    /// Blurs the room without the person, whose colors would otherwise glow around them.
    private func blurredRoom(_ picture: CIImage, mask: CIImage, strength: Double) -> CIImage {
        let area = picture.extent
        let scale = 0.25
        let radius = max(area.width, area.height) * (0.004 + 0.026 * min(1, max(0, strength))) * scale
        let shrink = CGAffineTransform(scaleX: scale, y: scale)
        let room = CIFilter.blendWithMask()
        room.inputImage = CIImage(color: .clear).cropped(to: area)
        room.backgroundImage = picture
        room.maskImage = mask
        guard let empty = room.outputImage else { return picture }
        let blurred = empty.transformed(by: shrink).clampedToExtent().applyingGaussianBlur(sigma: radius)
        let whole = picture.transformed(by: shrink).clampedToExtent().applyingGaussianBlur(sigma: radius)
        // Dividing by the blurred alpha fills the space behind the person with the colors around them.
        let filled = blurred.unpremultiplyingAlpha().settingAlphaOne(in: area.applying(shrink))
        let faded = CIFilter.blendWithAlphaMask()
        faded.inputImage = filled
        faded.backgroundImage = whole
        faded.maskImage = blurred
        return (faded.outputImage ?? whole).transformed(by: .init(scaleX: 1 / scale, y: 1 / scale))
    }

    /// Slightly lighter at the top, like a lit studio wall.
    static func studio(_ color: CIColor, in area: CGRect) -> CIImage {
        func shade(_ amount: CGFloat) -> CIColor {
            CIColor(red: min(1, color.red * amount), green: min(1, color.green * amount), blue: min(1, color.blue * amount))
        }
        let gradient = CIFilter.smoothLinearGradient()
        gradient.point0 = CGPoint(x: area.midX, y: area.minY)
        gradient.point1 = CGPoint(x: area.midX, y: area.maxY)
        gradient.color0 = shade(0.9)
        gradient.color1 = shade(1.06)
        return (gradient.outputImage ?? CIImage(color: color)).cropped(to: area)
    }

    /// Covers the area without stretching, keeping the middle of the photo.
    static func fill(_ photo: CIImage, in area: CGRect) -> CIImage {
        let scale = max(area.width / photo.extent.width, area.height / photo.extent.height)
        let sized = photo.transformed(by: .init(scaleX: scale, y: scale))
        return sized.transformed(by: .init(translationX: area.midX - sized.extent.midX, y: area.midY - sized.extent.midY))
            .clampedToExtent().cropped(to: area)
    }

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let size = CGSize(width: width, height: height)
        if pool == nil || poolSize != size {
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true,
            ] as CFDictionary, &pool)
            poolSize = size
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}

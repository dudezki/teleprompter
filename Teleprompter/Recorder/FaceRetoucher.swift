import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// How much to retouch the face, from 0 (off) to 1.
nonisolated struct FaceFilter: Equatable, Sendable {
    var skin = 0.0
    var lips = 0.0

    var isOn: Bool { skin > 0 || lips > 0 }
}

/// Smooths the skin and tints the lips of the largest face. It never changes the shape of anything.
/// Everything runs on the device. Use one instance from one queue: it follows the face over time.
nonisolated final class FaceRetoucher {
    /// Run this on a frame before calling `retouch`.
    let request = VNDetectFaceLandmarksRequest()
    /// False once the face has been gone for about half a second.
    private(set) var hasFace = true

    private var face: Face?
    /// Fades the effect in and out, so a missed frame doesn't make it blink.
    private var presence = 0.0
    private var missedFrames = 0
    private var tone: SkinTone?
    /// Kept until the light changes, because making it takes a moment.
    private var toneFilter: CIFilter?
    private var toneFilterTone: SkinTone?

    /// The strongest settings still look like the same person.
    private static let strongestSkin = 0.5
    private static let strongestLips = 0.32
    private static let lipColor = CIColor(red: 0.72, green: 0.37, blue: 0.41)

    init() { request.revision = VNDetectFaceLandmarksRequestRevision3 }

    func reset() {
        face = nil
        presence = 0
        missedFrames = 0
        tone = nil
        hasFace = true
    }

    func retouch(_ picture: CIImage, frame: CVPixelBuffer, filter: FaceFilter) -> CIImage {
        follow(in: picture.extent.size)
        guard let face, presence > 0 else { return picture }
        var result = picture
        if filter.skin > 0 { result = smooth(result, face: face, frame: frame, amount: filter.skin * Self.strongestSkin * presence) }
        if filter.lips > 0 { result = tint(result, face: face, amount: filter.lips * Self.strongestLips * presence) }
        return result
    }

    // MARK: Following the face

    private func follow(in size: CGSize) {
        let largest = request.results?.max { $0.boundingBox.width < $1.boundingBox.width }
        guard let largest, let found = Face(largest, in: size) else {
            missedFrames += 1
            presence = max(0, presence - 0.2)
            if presence == 0 { face = nil }
            if missedFrames > 15 { hasFace = false }
            return
        }
        missedFrames = 0
        hasFace = true
        presence = min(1, presence + 0.2)
        face = face.map { found.steadied(from: $0) } ?? found
    }

    // MARK: Skin

    private func smooth(_ picture: CIImage, face: Face, frame: CVPixelBuffer, amount: Double) -> CIImage {
        let area = face.skinArea.intersection(picture.extent).integral
        guard !area.isEmpty, let shape = face.skinMask(in: area), let skinOnly = skinColored(picture, face: face, frame: frame) else { return picture }
        let close = picture.cropped(to: area)

        // Averages nearby skin on a small copy, then enlarges it along the edges of the real picture,
        // so the sides of the nose and the jaw stay crisp.
        let shrink = CGAffineTransform(scaleX: 0.25, y: 0.25)
        let average = CIFilter.edgePreserveUpsample()
        average.inputImage = close
        average.smallImage = close.clampedToExtent().applyingGaussianBlur(sigma: face.width * 0.012)
            .transformed(by: shrink).cropped(to: area.applying(shrink))
        average.spatialSigma = 3
        average.lumaSigma = 0.04
        guard let even = average.outputImage?.cropped(to: area) else { return picture }

        let mask = CIFilter.multiplyCompositing()
        mask.inputImage = shape
        mask.backgroundImage = skinOnly.cropped(to: area).clampedToExtent().applyingGaussianBlur(sigma: face.width * 0.008).cropped(to: area)
        return blend(even, over: picture, mask: mask.outputImage, amount: amount)
    }

    /// White where the picture has the color of this person's cheeks. Hair, brows and beard stay out.
    private func skinColored(_ picture: CIImage, face: Face, frame: CVPixelBuffer) -> CIImage? {
        if let seen = SkinTone(in: frame, at: face.cheekSamples) {
            let steady = tone.map { seen.steadied(from: $0) } ?? seen
            tone = steady
            if toneFilter == nil || steady.differs(from: toneFilterTone) {
                toneFilterTone = steady
                let cube = CIFilter.colorCubeWithColorSpace()
                cube.cubeDimension = Float(SkinTone.cubeSize)
                cube.cubeData = steady.cube()
                cube.colorSpace = CGColorSpace(name: CGColorSpace.itur_709)
                toneFilter = cube
            }
        }
        toneFilter?.setValue(picture, forKey: kCIInputImageKey)
        return toneFilter?.outputImage
    }

    // MARK: Lips

    private func tint(_ picture: CIImage, face: Face, amount: Double) -> CIImage {
        let area = face.lipArea.intersection(picture.extent).integral
        guard !area.isEmpty, let mask = face.lipMask(in: area) else { return picture }
        // Takes the new color but keeps the light and shade of the real lips.
        let color = CIFilter.colorBlendMode()
        color.inputImage = CIImage(color: Self.lipColor).cropped(to: area)
        color.backgroundImage = picture.cropped(to: area)
        return blend(color.outputImage, over: picture, mask: mask, amount: amount)
    }

    private func blend(_ top: CIImage?, over picture: CIImage, mask: CIImage?, amount: Double) -> CIImage {
        guard let top, let mask else { return picture }
        let strength = CIFilter.colorMatrix()
        strength.inputImage = mask
        let row = CIVector(x: amount, y: 0, z: 0, w: 0)
        (strength.rVector, strength.gVector, strength.bVector) = (row, row, row)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = top
        blend.backgroundImage = picture
        blend.maskImage = strength.outputImage
        return blend.outputImage?.cropped(to: picture.extent) ?? picture
    }
}

/// The parts of a face that matter here, in the picture's pixels with the origin at the bottom left.
nonisolated struct Face {
    private(set) var parts: [[CGPoint]]
    private var contour: [CGPoint] { parts[0] }
    private var outerLips: [CGPoint] { parts[1] }
    private var innerLips: [CGPoint] { parts[2] }
    private var eyes: ArraySlice<[CGPoint]> { parts[3...4] }
    private var brows: ArraySlice<[CGPoint]> { parts[5...6] }
    private var nose: [CGPoint] { parts[7] }

    init?(_ observation: VNFaceObservation, in size: CGSize) {
        guard let marks = observation.landmarks else { return nil }
        let regions = [marks.faceContour, marks.outerLips, marks.innerLips, marks.leftEye, marks.rightEye,
                       marks.leftEyebrow, marks.rightEyebrow, marks.nose]
        self.init(parts: regions.compactMap { $0?.pointsInImage(imageSize: size) })
    }

    init?(parts: [[CGPoint]]) {
        guard parts.count == 8, parts.allSatisfy({ $0.count >= 3 }) else { return nil }
        self.parts = parts
        guard width > 40 else { return nil }
    }

    var width: CGFloat { Self.bounds(contour).width }

    /// Small shakes of the found points are averaged out; real movement is followed at once.
    func steadied(from last: Face) -> Face {
        guard zip(parts, last.parts).allSatisfy({ $0.count == $1.count }) else { return self }
        let still = width * 0.004, moving = width * 0.02
        var result = self
        for (index, points) in parts.enumerated() {
            let shifts = zip(points, last.parts[index]).map { hypot($0.x - $1.x, $0.y - $1.y) }
            let shift = shifts.reduce(0, +) / CGFloat(shifts.count)
            let follow = 0.35 + 0.65 * min(1, max(0, (shift - still) / (moving - still)))
            result.parts[index] = zip(points, last.parts[index]).map {
                CGPoint(x: $1.x + ($0.x - $1.x) * follow, y: $1.y + ($0.y - $1.y) * follow)
            }
        }
        return result
    }

    // MARK: Areas

    var lipArea: CGRect { Self.bounds(outerLips).insetBy(dx: -width * 0.06, dy: -width * 0.06) }

    /// From the chin to the top of the forehead. The contour itself ends near the brows.
    var skinArea: CGRect {
        let points = contour + forehead
        return Self.bounds(points).insetBy(dx: -width * 0.05, dy: -width * 0.05)
    }

    /// An arch above the brows, turned with the head.
    private var forehead: [CGPoint] {
        let (first, last) = (contour[0], contour[contour.count - 1])
        let middle = CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
        let chin = contour[contour.count / 2]
        let up = CGVector(dx: middle.x - chin.x, dy: middle.y - chin.y)
        return stride(from: 0.0, through: 1, by: 0.1).map { step in
            let angle = step * .pi
            let side = cos(angle), rise = sin(angle) * 0.62
            return CGPoint(x: middle.x + (last.x - first.x) / 2 * side + up.dx * rise,
                           y: middle.y + (last.y - first.y) / 2 * side + up.dy * rise)
        }
    }

    /// Spots on both cheeks, between the eyes and the mouth.
    var cheekSamples: [CGPoint] {
        let mouth = Self.center(outerLips)
        return eyes.flatMap { eye -> [CGPoint] in
            let eye = Self.center(eye)
            let step = width * 0.03
            // Straight below the eye, not toward the nose.
            let down = CGVector(dx: mouth.x - Self.center(eyes.flatMap { $0 }).x, dy: mouth.y - Self.center(eyes.flatMap { $0 }).y)
            let spot = CGPoint(x: eye.x + down.dx * 0.5, y: eye.y + down.dy * 0.5)
            return (-1...1).flatMap { x in (-1...1).map { y in CGPoint(x: spot.x + CGFloat(x) * step, y: spot.y + CGFloat(y) * step) } }
        }
    }

    // MARK: Masks

    func skinMask(in area: CGRect) -> CIImage? {
        Self.mask(in: area, longestSide: 256, softness: width * 0.018) { context in
            context.setFillColor(gray: 1, alpha: 1)
            Self.add(contour + forehead, to: context)
            context.fillPath()
            // The eyes, brows, nostrils, lips and any mustache stay sharp.
            context.setFillColor(gray: 0, alpha: 1)
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineJoin(.round)
            for (part, margin) in eyes.map({ ($0, 0.05) }) + brows.map({ ($0, 0.05) }) + [(outerLips, 0.16)] {
                context.setLineWidth(width * margin)
                Self.add(part, to: context)
                context.drawPath(using: .fillStroke)
            }
            let nostrils = Self.bounds(nose)
            context.fillEllipse(in: CGRect(x: nostrils.minX, y: nostrils.minY - width * 0.02, width: nostrils.width, height: width * 0.08))
        }
    }

    func lipMask(in area: CGRect) -> CIImage? {
        Self.mask(in: area, longestSide: 256, softness: width * 0.008) { context in
            // The opening between the lips is left out, so teeth keep their color.
            Self.add(outerLips, to: context, isSmooth: true)
            Self.add(innerLips, to: context, isSmooth: true)
            context.setFillColor(gray: 1, alpha: 1)
            context.fillPath(using: .evenOdd)
        }
    }

    private static func mask(in area: CGRect, longestSide: CGFloat, softness: CGFloat, draw: (CGContext) -> Void) -> CIImage? {
        let scale = min(1, longestSide / max(area.width, area.height))
        let width = Int((area.width * scale).rounded(.up)), height = Int((area.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -area.minX, y: -area.minY)
        draw(context)
        guard let drawing = context.makeImage() else { return nil }
        return CIImage(cgImage: drawing, options: [.colorSpace: NSNull()])
            .clampedToExtent().applyingGaussianBlur(sigma: softness * scale)
            .transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY).scaledBy(x: 1 / scale, y: 1 / scale))
            .cropped(to: area)
    }

    private static func add(_ points: [CGPoint], to context: CGContext, isSmooth: Bool = false) {
        guard isSmooth, let last = points.last else {
            context.addLines(between: points)
            context.closePath()
            return
        }
        func between(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        context.move(to: between(last, points[0]))
        for (index, point) in points.enumerated() {
            context.addQuadCurve(to: between(point, points[(index + 1) % points.count]), control: point)
        }
        context.closePath()
    }

    private static func bounds(_ points: [CGPoint]) -> CGRect {
        let x = points.map(\.x), y = points.map(\.y)
        guard let left = x.min(), let right = x.max(), let bottom = y.min(), let top = y.max() else { return .zero }
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }

    private static func center(_ points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }
}

/// The color of this person's skin in this light, measured from the picture so it fits any skin tone.
nonisolated struct SkinTone {
    static let cubeSize = 24
    private(set) var luma, blue, red: Double

    init(luma: Double, blue: Double, red: Double) { (self.luma, self.blue, self.red) = (luma, blue, red) }

    /// Reads the camera's brightness and color planes. Points have their origin at the bottom left.
    init?(in frame: CVPixelBuffer, at points: [CGPoint]) {
        guard CVPixelBufferGetPlaneCount(frame) == 2, CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let bright = CVPixelBufferGetBaseAddressOfPlane(frame, 0)?.assumingMemoryBound(to: UInt8.self),
              let color = CVPixelBufferGetBaseAddressOfPlane(frame, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        let brightRow = CVPixelBufferGetBytesPerRowOfPlane(frame, 0), colorRow = CVPixelBufferGetBytesPerRowOfPlane(frame, 1)
        var samples: [(luma: Double, blue: Double, red: Double)] = []
        for point in points {
            let x = Int(point.x), y = height - 1 - Int(point.y)
            guard x >= 0, y >= 0, x < width, y < height else { continue }
            let pair = (y / 2) * colorRow + (x / 2) * 2
            samples.append((Double(bright[y * brightRow + x]), Double(color[pair]), Double(color[pair + 1])))
        }
        guard samples.count >= points.count / 2, !samples.isEmpty else { return nil }
        let isVideoRange = CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let (black, lumaSpan, colorSpan) = isVideoRange ? (16.0, 219.0, 224.0) : (0.0, 255.0, 255.0)
        let middle = samples.count / 2
        luma = (samples.map(\.luma).sorted()[middle] - black) / lumaSpan
        blue = (samples.map(\.blue).sorted()[middle] - 128) / colorSpan
        red = (samples.map(\.red).sorted()[middle] - 128) / colorSpan
    }

    func steadied(from last: SkinTone) -> SkinTone {
        func mix(_ new: Double, _ old: Double) -> Double { old + (new - old) * 0.1 }
        return SkinTone(luma: mix(luma, last.luma), blue: mix(blue, last.blue), red: mix(red, last.red))
    }

    func differs(from other: SkinTone?) -> Bool {
        guard let other else { return true }
        return abs(luma - other.luma) > 0.01 || abs(blue - other.blue) > 0.004 || abs(red - other.red) > 0.004
    }

    /// 1 for skin and 0 for anything clearly darker or of another color.
    func match(red r: Double, green g: Double, blue b: Double) -> Double {
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        // Color fades in the shade, so it is compared at the same brightness.
        let scale = luma / max(y, 0.05)
        let distance = hypot((b - y) / 1.8556 * scale - blue, (r - y) / 1.5748 * scale - red)
        func step(_ value: Double, _ from: Double, _ to: Double) -> Double {
            let t = min(1, max(0, (value - from) / (to - from)))
            return t * t * (3 - 2 * t)
        }
        return step(y, luma * 0.4, luma * 0.65) * (1 - step(distance, 0.07, 0.14))
    }

    func cube() -> Data {
        let size = Self.cubeSize, top = Double(size - 1)
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            let value = Float(match(red: Double(r) / top, green: Double(g) / top, blue: Double(b) / top))
            values += [value, value, value, 1]
        } } }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

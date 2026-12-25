import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum BackgroundStyle: String, CaseIterable {
    case off, blur, plain, photo

    var title: String { rawValue.capitalized }

    /// Before there was a choice, a blur above zero meant it was on.
    static var initial: BackgroundStyle {
        UserDefaults.standard.double(forKey: Settings.blurKey) > 0 ? .blur : .off
    }
}

struct BackgroundColor: Identifiable {
    let id: Int
    let name: String
    let red, green, blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }

    static let all = [
        BackgroundColor(id: 0, name: "Light gray", red: 0.765, green: 0.78, blue: 0.79),
        BackgroundColor(id: 1, name: "Warm white", red: 0.95, green: 0.935, blue: 0.91),
        BackgroundColor(id: 2, name: "Navy", red: 0.185, green: 0.245, blue: 0.315),
        BackgroundColor(id: 3, name: "Charcoal", red: 0.17, green: 0.17, blue: 0.17),
    ]

    static func with(id: Int) -> BackgroundColor { all.first { $0.id == id } ?? all[0] }
}

/// The one photo kept for the background. It is a copy, so the original can be deleted from Photos.
enum BackgroundPhoto {
    enum Failure: Error { case unreadable }

    static var file: URL { .applicationSupportDirectory.appending(path: "Background.jpg") }

    static func load(from file: URL = file) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// Keeps an upright copy that is no larger than the video needs.
    static func save(_ data: Data, to file: URL = file) throws -> CGImage {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw Failure.unreadable }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Failure.unreadable
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unreadable }
        return image
    }
}

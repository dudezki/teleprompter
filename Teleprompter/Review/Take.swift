import Foundation
import Photos

/// A recorded video that stays in the app until it is saved or deleted.
struct Take: Identifiable, Equatable {
    let url: URL
    var note: String?
    var id: URL { url }

    static var folder: URL { .applicationSupportDirectory.appending(path: "Takes") }
    private var savedMark: URL { url.deletingPathExtension().appendingPathExtension("saved") }

    static func newURL() throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "\(UUID().uuidString).mov")
    }

    /// A take left behind when the app closed before it was saved.
    /// Takes that did reach Photos are cleaned up here instead.
    static func unfinished(in folder: URL = folder) -> Take? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let takes = files.filter { $0.pathExtension == "mov" }
            .map { Take(url: $0, note: "This take wasn’t saved last time.") }
        for take in takes where take.isSaved { take.delete() }
        return takes.first { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    private var isSaved: Bool { FileManager.default.fileExists(atPath: savedMark.path) }

    /// Remembers that the video is in Photos, in case the app closes while it is still being watched.
    func markSaved() { try? Data().write(to: savedMark) }

    func delete() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: savedMark)
    }

    enum SaveFailure: Error { case notAllowed }

    nonisolated func saveToPhotos() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveFailure.notAllowed }
        let url = url
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}

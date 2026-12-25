import Foundation
import SwiftData

@Model
final class Script {
    var title: String
    var body: String
    var updatedAt: Date

    init(title: String = "", body: String = "", updatedAt: Date = .now) {
        self.title = title
        self.body = body
        self.updatedAt = updatedAt
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let firstLine = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return firstLine.isEmpty ? "Untitled script" : firstLine
    }

    var isBlank: Bool {
        (title + body).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

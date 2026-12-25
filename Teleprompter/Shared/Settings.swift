import Foundation

/// Keys and ranges for the choices the app remembers between recordings.
enum Settings {
    static let speedKey = "wordsPerMinute"
    static let speedRange = 80.0...220.0
    static let textSizeKey = "textSize"
    static let defaultTextSize = 32.0
    static let textSizeRange = 20.0...56.0
    static let frontCameraKey = "usesFrontCamera"
    static let backgroundKey = "backgroundStyle"
    static let blurKey = "backgroundBlur"
    static let defaultBlur = 0.7
    static let blurRange = 0.1...1.0
    static let backgroundColorKey = "backgroundColor"
    static let smoothSkinKey = "smoothSkin"
    static let lipColorKey = "lipColor"
    static let eyeContactKey = "eyeContactLayout"
    /// Larger text would leave one or two words on a line of the narrow column.
    static let eyeContactMaxTextSize = 30.0
}

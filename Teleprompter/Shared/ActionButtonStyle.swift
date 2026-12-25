import SwiftUI

extension Color {
    /// Reserved for the primary action. Always pair it with black text.
    static let action = Color("Action")
}

/// The one primary action on a screen.
struct ActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.black)
            .frame(maxWidth: 480, minHeight: 50)
            .background(Color.action, in: .rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
    }
}

/// A 44-point icon button drawn on top of video.
struct IconButton: View {
    let title: String
    let symbol: String
    var tint = Color.white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 48, height: 48)
                .contentShape(.rect)
        }
        .accessibilityLabel(title)
    }
}

/// The primary action as a round icon, for screens where the picture fills everything.
struct RoundActionButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.black)
                .frame(width: 64, height: 64)
                .background(Color.action, in: .circle)
                .contentShape(.circle)
        }
        .accessibilityLabel(title)
    }
}

/// Darkens one edge of the picture so white controls stay readable, and fades out toward the middle.
struct Shade: View {
    let edge: Edge

    init(from edge: Edge) { self.edge = edge }

    var body: some View {
        let (start, end): (UnitPoint, UnitPoint) = switch edge {
        case .top: (.top, .bottom)
        case .bottom: (.bottom, .top)
        case .leading: (.leading, .trailing)
        case .trailing: (.trailing, .leading)
        }
        LinearGradient(stops: [
            .init(color: .black.opacity(0.8), location: 0),
            .init(color: .black.opacity(0.68), location: 0.55),
            .init(color: .black.opacity(0.3), location: 0.82),
            .init(color: .clear, location: 1),
        ], startPoint: start, endPoint: end)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

import SwiftUI

enum TvTheme {
    static let bgDark = Color(red: 11/255, green: 20/255, blue: 28/255)
    static let bgGlow = Color(red: 19/255, green: 52/255, blue: 78/255)
    static let cardFill = Color(red: 14/255, green: 25/255, blue: 36/255).opacity(0.92)
    static let cardFillActive = Color(red: 21/255, green: 56/255, blue: 84/255).opacity(0.96)
    static let borderSubtle = Color(red: 96/255, green: 130/255, blue: 158/255).opacity(0.32)
    static let accentCyan = Color(red: 79/255, green: 195/255, blue: 247/255)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.74)

    static var backgroundGradient: some View {
        ZStack {
            bgDark.ignoresSafeArea()
            RadialGradient(
                gradient: Gradient(colors: [bgGlow.opacity(0.7), bgDark]),
                center: .top,
                startRadius: 40,
                endRadius: 960
            )
            .ignoresSafeArea()
        }
    }
}

struct TvGlassModifier: ViewModifier {
    var active: Bool = false
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(active ? TvTheme.cardFillActive : TvTheme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(active ? TvTheme.accentCyan : TvTheme.borderSubtle, lineWidth: active ? 3 : 1.5)
            )
    }
}

extension View {
    func tvGlassCard(active: Bool = false, cornerRadius: CGFloat = 18) -> some View {
        modifier(TvGlassModifier(active: active, cornerRadius: cornerRadius))
    }
}

struct TvFocusCardStyle: ButtonStyle {
    var active: Bool = false
    var cornerRadius: CGFloat = 18
    var focusScale: CGFloat = 1.05

    func makeBody(configuration: Configuration) -> some View {
        TvFocusCardBody(
            configuration: configuration,
            active: active,
            cornerRadius: cornerRadius,
            focusScale: focusScale
        )
    }

    private struct TvFocusCardBody: View {
        let configuration: Configuration
        let active: Bool
        let cornerRadius: CGFloat
        let focusScale: CGFloat
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let highlighted = isFocused || active
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(highlighted ? TvTheme.cardFillActive : TvTheme.cardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(isFocused ? TvTheme.accentCyan : (active ? TvTheme.accentCyan.opacity(0.65) : TvTheme.borderSubtle), lineWidth: isFocused ? 4 : (active ? 2.5 : 1.5))
                )
                .shadow(color: isFocused ? TvTheme.accentCyan.opacity(0.45) : .clear, radius: isFocused ? 18 : 0, x: 0, y: 6)
                .scaleEffect(configuration.isPressed ? 0.98 : (isFocused ? focusScale : 1.0))
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

struct TvPosterImage: View {
    let urlString: String
    var contentMode: ContentMode = .fit

    var body: some View {
        if let url = URL(string: urlString), !urlString.isEmpty {
            AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
                switch phase {
                case .empty:
                    ZStack {
                        Color.black.opacity(0.28)
                        ProgressView()
                    }
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                case .failure:
                    placeholder
                @unknown default:
                    placeholder
                }
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.white.opacity(0.05)
            Image(systemName: "play.tv")
                .font(.system(size: 42, weight: .semibold))
                .foregroundColor(TvTheme.accentCyan.opacity(0.7))
        }
    }
}

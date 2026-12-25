import SwiftUI

enum LxbTheme {
    static let bgDark = Color(red: 11/255, green: 20/255, blue: 28/255)
    static let bgGlow = Color(red: 19/255, green: 52/255, blue: 78/255)
    static let cardFill = Color(red: 14/255, green: 25/255, blue: 36/255).opacity(0.92)
    static let cardFillActive = Color(red: 21/255, green: 56/255, blue: 84/255).opacity(0.95)
    static let borderSubtle = Color(red: 96/255, green: 130/255, blue: 158/255).opacity(0.32)
    static let accentCyan = Color(red: 79/255, green: 195/255, blue: 247/255)
    static let skyBlue = Color(red: 108/255, green: 171/255, blue: 221/255) // #6CABDD Man City Sky Blue
    static let pickerBg = Color(red: 13/255, green: 17/255, blue: 25/255) // #0D1119 Cinema 8 dark navy
    static let pickerAccent = Color(red: 58/255, green: 155/255, blue: 202/255) // #3A9BCA
    static let pickerCardNormal = Color(red: 24/255, green: 30/255, blue: 43/255) // #181E2B
    static let pickerCardWatched = Color(red: 26/255, green: 42/255, blue: 58/255) // #1A2A3A
    static let pickerResumeBg = Color(red: 31/255, green: 75/255, blue: 102/255) // #1F4B66
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.72)

    static var backgroundGradient: some View {
        BrandedBackgroundView(isTv: false)
    }
}

struct GlassCardModifier: ViewModifier {
    var active: Bool = false
    var cornerRadius: CGFloat = 14
    @ObservedObject private var branding = BrandingManager.shared

    func body(content: Content) -> some View {
        let baseFill = branding.hasCustomBackground
            ? (active ? Color(red: 21/255, green: 56/255, blue: 84/255).opacity(0.84) : Color(red: 14/255, green: 25/255, blue: 36/255).opacity(0.76))
            : (active ? LxbTheme.cardFillActive : LxbTheme.cardFill)
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(baseFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(active ? LxbTheme.accentCyan : LxbTheme.borderSubtle, lineWidth: active ? 2 : 1)
            )
    }
}

extension View {
    func lxbGlassCard(active: Bool = false, cornerRadius: CGFloat = 14) -> some View {
        modifier(GlassCardModifier(active: active, cornerRadius: cornerRadius))
    }
}

struct RemotePosterImage: View {
    let urlString: String
    var contentMode: ContentMode = .fit

    var body: some View {
        if let url = URL(string: urlString), !urlString.isEmpty {
            AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
                switch phase {
                case .empty:
                    ZStack {
                        Color.black.opacity(0.25)
                        ProgressView().tint(LxbTheme.accentCyan).scaleEffect(0.8)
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
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(LxbTheme.accentCyan.opacity(0.65))
        }
    }
}

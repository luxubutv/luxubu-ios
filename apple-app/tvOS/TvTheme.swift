import SwiftUI
import CoreImage
import UIKit

enum TvTheme {
    static let bgDark = Color(red: 11/255, green: 20/255, blue: 28/255)
    static let bgGlow = Color(red: 19/255, green: 52/255, blue: 78/255)
    static let cardFill = Color(red: 14/255, green: 25/255, blue: 36/255).opacity(0.92)
    static let cardFillActive = Color(red: 21/255, green: 56/255, blue: 84/255).opacity(0.96)
    static let borderSubtle = Color(red: 96/255, green: 130/255, blue: 158/255).opacity(0.32)
    static let accentCyan = Color(red: 79/255, green: 195/255, blue: 247/255)
    static let skyBlue = Color(red: 108/255, green: 171/255, blue: 221/255) // #6CABDD Man City Sky Blue
    static let pickerBg = Color(red: 13/255, green: 17/255, blue: 25/255) // #0D1119 Cinema 8 dark navy
    static let pickerAccent = Color(red: 58/255, green: 155/255, blue: 202/255) // #3A9BCA
    static let pickerCardNormal = Color(red: 24/255, green: 30/255, blue: 43/255) // #181E2B
    static let pickerCardWatched = Color(red: 26/255, green: 42/255, blue: 58/255) // #1A2A3A
    static let pickerResumeBg = Color(red: 31/255, green: 75/255, blue: 102/255) // #1F4B66
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.74)

    static var backgroundGradient: some View {
        BrandedBackgroundView(isTv: true)
    }
}

struct TvGlassModifier: ViewModifier {
    var active: Bool = false
    var cornerRadius: CGFloat = 18
    @ObservedObject private var branding = BrandingManager.shared

    func body(content: Content) -> some View {
        let fill = branding.hasCustomBackground
            ? (active ? Color(red: 21/255, green: 56/255, blue: 84/255).opacity(0.84) : Color(red: 14/255, green: 25/255, blue: 36/255).opacity(0.76))
            : (active ? TvTheme.cardFillActive : TvTheme.cardFill)
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(active ? TvTheme.skyBlue : TvTheme.borderSubtle, lineWidth: active ? 3 : 1.5)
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
    var focusBorderColor: Color = TvTheme.skyBlue

    func makeBody(configuration: Configuration) -> some View {
        TvFocusCardBody(
            configuration: configuration,
            active: active,
            cornerRadius: cornerRadius,
            focusScale: focusScale,
            focusBorderColor: focusBorderColor
        )
    }

    private struct TvFocusCardBody: View {
        let configuration: Configuration
        let active: Bool
        let cornerRadius: CGFloat
        let focusScale: CGFloat
        let focusBorderColor: Color
        @Environment(\.isFocused) private var isFocused
        @ObservedObject private var branding = BrandingManager.shared

        var body: some View {
            let highlighted = isFocused || active
            let fill = branding.hasCustomBackground
                ? (highlighted ? Color(red: 21/255, green: 56/255, blue: 84/255).opacity(0.86) : Color(red: 14/255, green: 25/255, blue: 36/255).opacity(0.76))
                : (highlighted ? TvTheme.cardFillActive : TvTheme.cardFill)
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(isFocused ? focusBorderColor : (active ? focusBorderColor.opacity(0.68) : TvTheme.borderSubtle), lineWidth: isFocused ? 4 : (active ? 2.5 : 1.5))
                )
                .shadow(color: isFocused ? focusBorderColor.opacity(0.45) : .clear, radius: isFocused ? 18 : 0, x: 0, y: 6)
                .scaleEffect(configuration.isPressed ? 0.98 : (isFocused ? focusScale : 1.0))
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

/// Cinema-8-parity Episode Card focus style on tvOS: #3A9BCA focus border, 1.04x scale, #1A2A3A watched highlight.
struct TvEpisodeCardFocusStyle: ButtonStyle {
    var isWatched: Bool = false
    var cornerRadius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        TvEpisodeCardBody(
            configuration: configuration,
            isWatched: isWatched,
            cornerRadius: cornerRadius
        )
    }

    private struct TvEpisodeCardBody: View {
        let configuration: Configuration
        let isWatched: Bool
        let cornerRadius: CGFloat
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(isFocused ? TvTheme.pickerResumeBg : (isWatched ? TvTheme.pickerCardWatched : TvTheme.pickerCardNormal))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(isFocused ? TvTheme.pickerAccent : (isWatched ? TvTheme.pickerAccent : Color.white.opacity(0.16)), lineWidth: isFocused ? 4 : (isWatched ? 2.2 : 1.2))
                )
                .shadow(color: isFocused ? TvTheme.pickerAccent.opacity(0.45) : .clear, radius: isFocused ? 16 : 0, x: 0, y: 5)
                .scaleEffect(configuration.isPressed ? 0.97 : (isFocused ? 1.04 : 1.0))
                .animation(.easeOut(duration: 0.15), value: isFocused)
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

/// Crisp, aspect-safe 1:1 local QR code generator (Task 7: CIQRCodeGenerator + .interpolation(.none) + white quiet zone).
enum TvQrCodeGenerator {
    private static let context = CIContext()

    static func generate(from text: String, scale: CGFloat = 10) -> UIImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Dedicated sharp square INFO QR card for Apple TV (prevents 16:9 horizontal stretching on square QR codes).
struct TvInfoCardView: View {
    let channel: ChannelItem

    private var qrPayloadUrl: String {
        let low = channel.name.lowercased()
        if low.contains("telegram") || low.contains("chiaseungdung") {
            return "https://t.me/chiaseungdung"
        }
        if channel.url.hasPrefix("https://") || channel.url.hasPrefix("http://") {
            return channel.url
        }
        return "https://tvluxubu.pages.dev/"
    }

    private var subtitleText: String {
        let low = channel.name.lowercased()
        if low.contains("telegram") || low.contains("chiaseungdung") {
            return "@chiaseungdung"
        }
        return "tvluxubu.pages.dev"
    }

    private var hintText: String {
        let low = channel.name.lowercased()
        if low.contains("telegram") || low.contains("chiaseungdung") {
            return "Quét mã QR để tham gia nhóm hỗ trợ"
        }
        return "Quét mã QR để tải bản cập nhật mới nhất"
    }

    var body: some View {
        HStack(spacing: 22) {
            ZStack {
                Color.white
                if let qrImg = TvQrCodeGenerator.generate(from: qrPayloadUrl, scale: 12) {
                    Image(uiImage: qrImg)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(14)
                } else {
                    TvPosterImage(urlString: channel.logo, contentMode: .fit)
                        .padding(10)
                }
            }
            .frame(width: 196, height: 196)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                Text(SubtitleSanitizer.cleanMovieTitle(channel.name))
                    .font(.headline.weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                Text(subtitleText)
                    .font(.callout.weight(.semibold))
                    .foregroundColor(TvTheme.skyBlue)
                    .lineLimit(1)
                Text(hintText)
                    .font(.caption)
                    .foregroundColor(TvTheme.textSecondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 236, alignment: .leading)
    }
}

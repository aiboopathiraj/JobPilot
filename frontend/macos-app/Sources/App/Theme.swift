import SwiftUI
import AppKit

enum JPTheme {
    static let accent = Color(red: 0.27, green: 0.35, blue: 0.94)
    static let accentSecondary = Color(red: 0.48, green: 0.30, blue: 0.93)
    static let accentGradient = LinearGradient(
        colors: [accent, accentSecondary],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let chatBackground = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let elevatedSurface = Color(nsColor: .textBackgroundColor)
    static let hairline = Color(nsColor: .separatorColor).opacity(0.55)
    static let secondaryText = Color(nsColor: .secondaryLabelColor)
    static let tertiaryText = Color(nsColor: .tertiaryLabelColor)
    static let success = Color(red: 0.11, green: 0.60, blue: 0.39)
    static let warning = Color(red: 0.90, green: 0.53, blue: 0.11)
    static let danger = Color(red: 0.84, green: 0.24, blue: 0.24)
    static let stopFill = Color(red: 0.20, green: 0.23, blue: 0.30)
    static let cardRadius: CGFloat = 12
    static let bubbleRadius: CGFloat = 16
}

struct BrandMark: View {
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(JPTheme.accentGradient)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: "briefcase.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundColor(.white)
            )
            .shadow(color: JPTheme.accent.opacity(0.28), radius: 5, x: 0, y: 2)
    }
}

struct StatusPill: View {
    let text: String
    var icon: String? = nil
    var tint: Color = JPTheme.accent
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundColor(filled ? .white : tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.12)))
        )
        .overlay(
            Capsule()
                .stroke(filled ? Color.clear : tint.opacity(0.22), lineWidth: 1)
        )
    }
}

struct CardBackground: ViewModifier {
    var radius: CGFloat = JPTheme.cardRadius
    var fill: Color = JPTheme.surface
    var stroke: Color = JPTheme.hairline

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(stroke, lineWidth: 1)
            )
    }
}

extension View {
    func cardBackground(
        radius: CGFloat = JPTheme.cardRadius,
        fill: Color = JPTheme.surface,
        stroke: Color = JPTheme.hairline
    ) -> some View {
        modifier(CardBackground(radius: radius, fill: fill, stroke: stroke))
    }
}

enum JPMacOS {
    /// Opens the SwiftUI `Settings` scene. macOS 12 uses the older
    /// `showPreferencesWindow:` action; macOS 13+ uses `showSettingsWindow:`.
    static func openSettings() {
        if #available(macOS 13.0, *) {
            if NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
                return
            }
        }
        NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
    }
}

enum JPFormat {
    static func relativeShort(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "now" }
        if seconds < 3_600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return "\(seconds / 3_600)h" }
        if seconds < 7 * 86_400 { return "\(seconds / 86_400)d" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }

    static func prettyJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys]
              ),
              let text = String(data: pretty, encoding: .utf8) else {
            return raw
        }
        return text
    }
}

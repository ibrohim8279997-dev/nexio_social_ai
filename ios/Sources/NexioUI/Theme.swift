import SwiftUI
import UIKit
import NexioDomain

public enum Nexio {
    /// Brand blue #1677FF: fills, icons and progress bars (3:1 is enough for those).
    public static let primary = Color(hex: 0x1677FF)
    /// Blue for text and links: lighter on dark surfaces, darker on light ones, so it reaches 4.5:1 on both.
    public static let primaryText = adaptive(dark: 0x5A9EFF, light: 0x1263D4)
    /// Behind white button labels: the brand blue made 7% darker, 4.6:1 against white (plain #1677FF gives 4.1:1).
    public static let primaryFill = Color(hex: 0x146FED)
    public static let violet = Color(hex: 0x8B5CF6)
    // The palette colours are used as text and chip colours as well, so on light surfaces they switch to darker
    // shades that keep 4.5:1. Dark mode uses the palette values (danger is nudged lighter to pass).
    public static let accent = adaptive(dark: 0x29B6FF, light: 0x1A73A1)
    public static let success = adaptive(dark: 0x25D695, light: 0x157C56)
    public static let warning = adaptive(dark: 0xFFB547, light: 0x916728)
    public static let danger = adaptive(dark: 0xFF6B76, light: 0xB54149)

    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    public static func background(_ s: ColorScheme) -> Color { s == .dark ? Color(hex: 0x071426) : Color(hex: 0xF3F6FB) }
    /// Secondary surface: tab bar, grouped lists and sheets sit on this, one step lighter than the page.
    public static func backgroundSecondary(_ s: ColorScheme) -> Color { s == .dark ? Color(hex: 0x0B1B31) : Color(hex: 0xE8EEF7) }
    public static func card(_ s: ColorScheme) -> Color { s == .dark ? Color(hex: 0x102746) : .white }
    public static func outline(_ s: ColorScheme) -> Color { s == .dark ? Color(hex: 0x1E3B63) : Color(hex: 0xD5DFEC) }
    public static func muted(_ s: ColorScheme) -> Color { s == .dark ? Color(hex: 0x91A4BC) : Color(hex: 0x5A6B82) }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct Card<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Nexio.card(scheme), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Nexio.outline(scheme)))
    }
}

struct Chip: View {
    let text: String; var color: Color = Nexio.primaryText
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true).lineLimit(2).minimumScaleFactor(0.8).padding(.horizontal, 10).padding(.vertical, 4)
            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
    }
}

struct ErrorBanner: View {
    let message: String?
    var body: some View {
        if let message { Text(message).font(.footnote).foregroundStyle(Nexio.danger).frame(maxWidth: .infinity, alignment: .leading) }
    }
}

extension View {
    /// Text field on a card-coloured, outlined box instead of the system's near-black rounded field.
    func nexioField() -> some View { modifier(NexioFieldModifier()) }
}

private struct NexioFieldModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).padding(12)
            .background(Nexio.card(scheme), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Nexio.outline(scheme)))
    }
}

/// A Form whose rows use the card colour on the navy page, instead of the system's grey.
struct NexioForm<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: Content
    var body: some View {
        Form { Group { content }.listRowBackground(Nexio.card(scheme)) }
            .scrollContentBackground(.hidden)
            .background(Nexio.background(scheme))
    }
}

/// A field with its label always visible above it. A placeholder is not enough: at the largest text sizes iOS shrinks it
/// and in light mode it is very faint. The label is also what VoiceOver reads.
struct FormField<Field: View>: View {
    let label: String
    @ViewBuilder var field: Field
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.footnote).foregroundStyle(.secondary)
            field.accessibilityLabel(label)
        }
    }
}

/// Side by side normally; stacked at accessibility text sizes, where a narrow column would break words mid-way.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: .center, spacing: spacing))
        layout { content }
    }
}

extension View {
    /// Keeps content at a readable width on iPad and landscape, centred; on iPhone it changes nothing.
    func readableWidth() -> some View {
        frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
}

extension TaskStatus {
    /// planned (queued), running, waiting for approval, completed, failed: each has its own wording.
    var label: String { tr("plan_status_\(rawValue.lowercased())") }

    var color: Color {
        switch self {
        case .completed: Nexio.success
        case .failed, .cancelled: Nexio.danger
        case .waitingApproval, .needsCorrection: Nexio.warning
        default: Nexio.primaryText
        }
    }
}

/// Filled call-to-action button: white label on `Nexio.primaryFill`, 4.6:1.
struct NexioProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Nexio.primaryFill.opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 10))
    }
}

extension ButtonStyle where Self == NexioProminentButtonStyle {
    static var nexioProminent: NexioProminentButtonStyle { NexioProminentButtonStyle() }
}

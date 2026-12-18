import SwiftUI

// The 27 SDK also exports a State macro. Name the property wrapper explicitly
// so the same code builds with Command Line Tools, which omit SwiftUIMacros.
typealias ViewState<Value> = SwiftUI.State<Value>

enum PowerStyle {
    static func mint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.28, green: 0.93, blue: 0.77) : Color(red: 0, green: 0.49, blue: 0.40)
    }
    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.067, green: 0.087, blue: 0.113) : Color(red: 0.94, green: 0.957, blue: 0.973)
    }
}

extension DetailSection {
    func tint(_ scheme: ColorScheme) -> Color {
        switch self {
        case .activity: .blue
        case .history: .indigo
        case .battery: PowerStyle.mint(scheme)
        case .cooling: .teal
        case .settings: .secondary
        }
    }
}

private struct PowerSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content.background(scheme == .dark ? Color(red: 0.105, green: 0.134, blue: 0.166) : Color.white, in: shape)
            .overlay(shape.stroke(Color.primary.opacity(scheme == .dark ? 0.08 : 0.045), lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .dark ? 0.07 : 0.025), radius: 5, y: 2)
    }
}

extension View {
    func powerSurface() -> some View { modifier(PowerSurface()) }
}

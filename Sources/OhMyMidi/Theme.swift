import OMMRender
import SwiftUI

/// The interface wears the look's own colours, so picture and controls read as one surface.
struct Theme: Equatable {
    var ground = Color.white, ink = Color.black, accent = Color.red
    var isLight = true

    init() {}
    init(_ palette: Palette) {
        ground = Color(hex: palette.ground)
        ink = Color(hex: palette.ink)
        accent = Color(hex: palette.accent)
        isLight = palette.isLight
    }

    /// Secondary text. Stays above 4.5:1 on every built-in ground.
    var quiet: Color { ink.opacity(0.72) }
    var faint: Color { ink.opacity(0.14) }
    var wash: Color { ink.opacity(0.06) }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme() }
extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

extension Color {
    init(hex: String) {
        let c = LinearColor(hex: hex).srgb
        self.init(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
    var hex: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "000000" }
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255 + 0.5), Int(c.greenComponent * 255 + 0.5), Int(c.blueComponent * 255 + 0.5))
    }
}

/// 8 pt grid, one corner radius, three type sizes.
enum Metric {
    /// Every line of a panel.
    static let row: CGFloat = 28
    static let corner: CGFloat = 8
    static let topBar: CGFloat = 52
    static let deck: CGFloat = 88
    static let panel: CGFloat = 304
}

extension Font {
    static let lead = Font.system(size: 17, weight: .semibold)
    static let body13 = Font.system(size: 13)
    static let small = Font.system(size: 11)
    static let heading = Font.system(size: 13, weight: .semibold)
}

extension Animation {
    /// A drop settling. Used for anything that moves under its own weight.
    static let settle = Animation.spring(response: 0.38, dampingFraction: 0.78)
    static let quick = Animation.spring(response: 0.22, dampingFraction: 0.86)
}

struct WordButtonStyle: ButtonStyle {
    var isOn = true
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovers = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body13)
            .foregroundStyle(isOn ? theme.ink : theme.quiet)
            .fontWeight(isOn ? .medium : .regular)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(theme.ink.opacity(configuration.isPressed ? 0.14 : hovers ? 0.07 : 0), in: .rect(cornerRadius: Metric.corner))
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovers = $0 }
            .animation(.quick, value: hovers)
    }
}

/// A button the width of its column.
struct BarButtonStyle: ButtonStyle {
    var isMain = false
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovers = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(isMain ? .heading : .body13)
            .foregroundStyle(isMain ? theme.ground : theme.ink)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity).frame(height: isMain ? 40 : Metric.row)
            .background(isMain ? theme.ink.opacity(configuration.isPressed ? 0.8 : hovers ? 0.9 : 1) : theme.ink.opacity(configuration.isPressed ? 0.18 : hovers ? 0.11 : 0.06), in: .rect(cornerRadius: Metric.corner))
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovers = $0 }
            .animation(.quick, value: hovers)
    }
}

extension ButtonStyle where Self == BarButtonStyle {
    static var bar: BarButtonStyle { BarButtonStyle() }
    static var mainBar: BarButtonStyle { BarButtonStyle(isMain: true) }
}

extension ButtonStyle where Self == WordButtonStyle {
    static var word: WordButtonStyle { WordButtonStyle() }
    static func word(isOn: Bool) -> WordButtonStyle { WordButtonStyle(isOn: isOn) }
}

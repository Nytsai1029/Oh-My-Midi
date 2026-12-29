import AppKit
import OMMRender
import SwiftUI

/// The interface wears the look's own colours, so picture and controls read as one surface.
struct Theme: Equatable {
    var ground = Color.white, ink = Color.black, accent = Color.red
    var isLight = true
    /// Whether the Mac asks for more contrast.
    var isStrong = false
    private var quietShare = 0.72, markShare = 0.58, pictureShare = 0.72
    private var pictureGround = Color.white, pictureAccent = Color.red

    init() {}
    init(_ palette: Palette, isStrong: Bool) {
        self.isStrong = isStrong
        let panel = palette.panel
        ground = Color(hex: panel.ground)
        quietShare = Double(panel.quiet); markShare = Double(panel.mark); pictureShare = Double(panel.quietOverPicture)
        ink = Color(hex: palette.ink)
        accent = Color(hex: panel.accent)
        pictureGround = Color(hex: palette.ground); pictureAccent = Color(hex: palette.accent)
        isLight = palette.isLight
    }

    /// Secondary text, at 4.5:1 or more.
    var quiet: Color { ink.opacity(isStrong ? max(0.92, quietShare) : quietShare) }
    /// Marks that tell a value or a state, at 3:1 or more.
    var mark: Color { ink.opacity(isStrong ? 0.92 : markShare) }
    var faint: Color { ink.opacity(isStrong ? 0.4 : 0.14) }
    var wash: Color { ink.opacity(isStrong ? 0.14 : 0.06) }
    /// The same for controls on the picture or on a strip of its own colour.
    var overPicture: Theme {
        var theme = self
        theme.ground = pictureGround
        theme.accent = pictureAccent
        theme.quietShare = pictureShare
        return theme
    }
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

/// 8 pt grid, one corner radius, few type sizes.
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
    /// Names of the parts of a panel, a step above the settings in them.
    static let section = Font.system(size: 15, weight: .semibold)
}

// Three levels, told apart by size, by shape and by where they begin: a part's name is bare text at the edge,
// its settings are bars one step in, and what belongs to a single setting is another step in.
extension View {
    /// A setting's bar.
    func settingBar() -> some View { modifier(SettingBar()) }
    /// One step in: belongs to the name or the setting above it.
    func belongsAbove() -> some View { padding(.leading, 16) }
}
private struct SettingBar: ViewModifier {
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View { content.background(theme.wash, in: .rect(cornerRadius: Metric.corner)) }
}

extension Animation {
    /// A drop settling. Used for anything that moves under its own weight.
    static var settle: Animation { isCalm ? .easeOut(duration: 0.12) : .spring(response: 0.38, dampingFraction: 0.78) }
    static var quick: Animation { isCalm ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.86) }
    /// Whether the Mac asks for less movement.
    static var isCalm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// What is chosen on a bar: a wash with a line at its foot, as on the bar of a value.
struct ChosenBar: View {
    @Environment(\.theme) private var theme
    var body: some View {
        ZStack(alignment: .bottom) {
            Rectangle().fill(theme.ink.opacity(0.09))
            Rectangle().fill(theme.ink).frame(height: 2)
        }
        .clipShape(.rect(cornerRadius: Metric.corner))
    }
}

/// A line of a list.
struct ListButtonStyle: ButtonStyle {
    var isOn = false
    @Environment(\.theme) private var theme
    @State private var hovers = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(theme.ink.opacity(configuration.isPressed ? 0.16 : isOn ? 0.10 : hovers ? 0.06 : 0), in: .rect(cornerRadius: Metric.corner))
            .contentShape(.rect)
            .onHover { hovers = $0 }
    }
}

struct WordButtonStyle: ButtonStyle {
    var isOn = true
    /// One of a few places to be, with a line under the one that is open.
    var isTab = false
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
            .overlay(alignment: .bottom) { if isTab, isOn { Capsule().fill(theme.ink).frame(height: 2).padding(.horizontal, 10) } }
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovers = $0 }
            .animation(.quick, value: hovers)
    }
}

/// A button the width of its column.
struct BarButtonStyle: ButtonStyle {
    var isMain = false, isOn = false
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
            .overlay { if isOn { ChosenBar() } }
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovers = $0 }
            .animation(.quick, value: hovers)
    }
}

extension ButtonStyle where Self == BarButtonStyle {
    static var bar: BarButtonStyle { BarButtonStyle() }
    static func bar(isOn: Bool) -> BarButtonStyle { BarButtonStyle(isOn: isOn) }
    static var mainBar: BarButtonStyle { BarButtonStyle(isMain: true) }
}

extension ButtonStyle where Self == ListButtonStyle {
    static func list(isOn: Bool = false) -> ListButtonStyle { ListButtonStyle(isOn: isOn) }
}

extension ButtonStyle where Self == WordButtonStyle {
    static var word: WordButtonStyle { WordButtonStyle() }
    static func word(isOn: Bool) -> WordButtonStyle { WordButtonStyle(isOn: isOn) }
    static func tab(isOn: Bool) -> WordButtonStyle { WordButtonStyle(isOn: isOn, isTab: true) }
}

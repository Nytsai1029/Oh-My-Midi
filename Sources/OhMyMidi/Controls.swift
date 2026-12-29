import AppKit
import OMMCore
import OMMRender
import SwiftUI

// The parts panels are made of. Each fills one 28 pt line, so names, numbers and edges line up down the whole panel.

/// How a value reads as a number.
struct Readout {
    var scale: Float = 1
    var unit = ""
    /// Digits after the point, or nil for as many as a value of that size needs.
    var digits: Int?
    /// Seconds as minutes and seconds.
    var isTime = false

    init(scale: Float = 1, unit: String = "", digits: Int? = nil, isTime: Bool = false) { self.scale = scale; self.unit = unit; self.digits = digits; self.isTime = isTime }
    init(_ unit: ParameterSpec.Unit) {
        switch unit {
        case .share: self.init(scale: 100, digits: 0)
        case .count: self.init(digits: 0)
        case .seconds: self.init(unit: " s", digits: 1)
        case .metres: self.init(unit: " m", digits: 1)
        case .times: self.init(unit: "×", digits: 2)
        case .stops: self.init(unit: " EV", digits: 1)
        }
    }

    func text(_ value: Float) -> String {
        if isTime { return TimeLabel.text(Double(value)) }
        let v = value * scale
        return String(format: "%.\(digits ?? (abs(v) >= 9.95 ? 0 : 2))f", v).replacing("-", with: "−") + unit
    }
    func value(_ text: String) -> Float? {
        if isTime, text.contains(":") {
            let parts = text.split(separator: ":").map { Float($0.trimmingCharacters(in: .whitespaces)) }
            return parts.contains { $0 == nil } ? nil : parts.reduce(0) { $0 * 60 + $1! }
        }
        let plain = text.replacing("−", with: "-").replacing(",", with: ".").filter { $0.isNumber || $0 == "." || $0 == "-" }
        return Float(plain).map { $0 / scale }
    }
}

/// A value as a bar. Drag anywhere to change it, with Shift for small steps; double-click to put it back; click the number to type.
struct ValueRow: View {
    let name: String
    let range: ClosedRange<Float>
    let standard: Float
    @Binding var value: Float
    var readout = Readout()
    /// The value with the music's signals added, when any are connected.
    var live: ((SignalFrame) -> Float)?
    var isTarget = false

    @Environment(\.theme) private var theme
    @State private var hovers = false
    @State private var width: CGFloat = 1
    @State private var lastX: CGFloat?
    @State private var isTyping = false
    @State private var typed = ""
    @FocusState private var isFocused: Bool

    private var span: Float { range.upperBound - range.lowerBound }
    private func share(_ v: Float) -> CGFloat { CGFloat(min(1, max(0, (v - range.lowerBound) / span))) }
    private var isChanged: Bool { abs(value - standard) > span / 1000 }

    var body: some View {
        HStack(spacing: 8) {
            Text(name).lineLimit(1).minimumScaleFactor(0.85).foregroundStyle(isChanged ? theme.ink : theme.quiet)
            Spacer(minLength: 0)
            number
        }
        .font(.body13)
        .padding(.horizontal, 8)
        .frame(height: Metric.row)
        .background(alignment: .leading) { bar }
        .clipShape(.rect(cornerRadius: Metric.corner))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max(1, $0) }
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
            // Moves by as much as the pointer does, so grabbing the bar never makes the value jump.
            let step = drag.location.x - (lastX ?? drag.startLocation.x)
            lastX = drag.location.x
            set(value + Float(step / width) * span * (NSEvent.modifierFlags.contains(.shift) ? 0.1 : 1))
        }.onEnded { _ in lastX = nil })
        .simultaneousGesture(TapGesture(count: 2).onEnded { if !isTyping { value = standard } })
        .pointerStyle(isTyping ? .horizontalText : .columnResize)
        .onHover { hovers = $0 }
        .animation(.quick, value: isTarget)
        .animation(.quick, value: hovers)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { set($0) }), in: range) { Text(name) }.accessibilityValue(readout.text(value))
        }
    }

    private func set(_ new: Float) { value = min(range.upperBound, max(range.lowerBound, new)) }

    private var bar: some View {
        // Values that go both ways fill from their middle.
        let zero = range.lowerBound < 0 ? share(0) : 0, here = share(value), isActive = hovers || lastX != nil || isTarget
        // Marks stay at the foot of the bar, clear of the words.
        return ZStack(alignment: .bottomLeading) {
            Rectangle().fill(theme.ink.opacity(isTarget ? 0.16 : hovers ? 0.09 : 0.06))
            Rectangle().fill(theme.ink.opacity(0.08)).frame(width: width * abs(here - zero)).offset(x: width * min(here, zero))
            // In the middle of its bar a value of nothing still needs something to see.
            let length = max(width * abs(here - zero), zero > 0 ? 8 : 0)
            Rectangle().fill(isActive || isChanged ? theme.ink.opacity(0.9) : theme.mark).frame(width: length, height: 2)
                .offset(x: abs(here - zero) * width < length ? width * zero - length / 2 : width * min(here, zero))
            // Where the music is holding the value.
            if let live { Follower(color: theme.accent) { CGRect(x: (width - 4) * share(live($0.signals)), y: Metric.row - 9, width: 4, height: 9) } }
        }
    }

    @ViewBuilder private var number: some View {
        if isTyping {
            TextField("", text: $typed)
                .textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit().foregroundStyle(theme.ink)
                .frame(width: 64)
                .focused($isFocused)
                .onSubmit(finish)
                .onExitCommand { isTyping = false }
                .onChange(of: isFocused) { if !isFocused { finish() } }
                .onAppear { isFocused = true }
        } else {
            Text(readout.text(value)).monospacedDigit().foregroundStyle(isChanged || hovers ? theme.ink : theme.quiet)
                .contentShape(.rect)
                .onTapGesture { typed = readout.text(value); isTyping = true }
                .pointerStyle(.horizontalText)
        }
    }

    private func finish() {
        guard isTyping else { return }
        if let new = readout.value(typed) { set(new) }
        isTyping = false
    }
}

/// One of a few options. All of them show if they fit beside the name or below it; otherwise the line opens a menu.
struct ChoiceRow: View {
    let name: String
    let options: [String]
    @Binding var selection: Int
    @Environment(\.theme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(name).font(.body13).foregroundStyle(theme.quiet).fixedSize().padding(.leading, 8)
                Spacer(minLength: 8)
                Segments(options: options, selection: $selection)
            }
            .settingBar()
            if options.count < 5 {
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.body13).foregroundStyle(theme.quiet).lineLimit(1).padding(.leading, 8).frame(height: 24)
                    Segments(options: options, selection: $selection, fills: true)
                }
                .settingBar()
            }
            MenuRow(name: name, options: options, selection: $selection)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// Options side by side. They have no ground of their own, but lie on the bar of the setting they belong to.
struct Segments: View {
    let options: [String]
    @Binding var selection: Int
    var fills = false
    @Environment(\.theme) private var theme
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                let isOn = index == selection
                Button { selection = index } label: {
                    Text(options[index]).font(.body13).fontWeight(isOn ? .medium : .regular).foregroundStyle(isOn ? theme.ink : theme.quiet)
                        .fixedSize().padding(.horizontal, 8)
                        .frame(maxWidth: fills ? .infinity : nil).frame(height: Metric.row)
                        .background { if isOn { ChosenBar().matchedGeometryEffect(id: "on", in: space) } }
                }
                .buttonStyle(.list())
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .animation(.quick, value: selection)
    }
}

/// A line that opens something: its name on the left, what is chosen on the right.
struct BarLabel: View {
    let name: String, value: String
    var font: Font = .body13
    @Environment(\.theme) private var theme
    @State private var hovers = false

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(.body13).foregroundStyle(theme.quiet).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            Text(value).font(font).foregroundStyle(theme.ink).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.quiet)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity).frame(height: Metric.row)
        .background(theme.ink.opacity(hovers ? 0.09 : 0.06), in: .rect(cornerRadius: Metric.corner))
        .contentShape(.rect)
        .onHover { hovers = $0 }
        .animation(.quick, value: hovers)
    }
}

struct MenuRow: View {
    let name: String
    let options: [String]
    @Binding var selection: Int

    var body: some View {
        Menu {
            Picker(name, selection: $selection) { ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) } }.pickerStyle(.inline).labelsHidden()
        } label: { BarLabel(name: name, value: options.indices.contains(selection) ? options[selection] : "") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityRepresentation { Picker(name, selection: $selection) { ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) } }.pickerStyle(.menu).labelsHidden() }
    }
}

struct SwitchRow: View {
    let name: String
    @Binding var isOn: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        Button { withAnimation(.quick) { isOn.toggle() } } label: {
            HStack(spacing: 8) {
                Text(name).font(.body13).foregroundStyle(isOn ? theme.ink : theme.quiet).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                SwitchMark(isOn: isOn)
            }
            .padding(.horizontal, 8)
            .frame(height: Metric.row)
            .settingBar()
        }
        .buttonStyle(.list())
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(tr(isOn ? "On" : "Off"))
    }
}

struct SwitchMark: View {
    let isOn: Bool
    /// Larger where it stands for a whole part rather than for one setting.
    var isMain = false
    @Environment(\.theme) private var theme
    var body: some View {
        Capsule().fill(isOn ? theme.ink : theme.faint).frame(width: isMain ? 30 : 24, height: isMain ? 18 : 14)
            .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(isOn ? theme.ground : theme.ink.opacity(0.6)).padding(3) }
    }
}

/// A part of a panel that folds away. Its title offers to put changed values back.
struct PanelSection<Content: View>: View {
    let title: String
    /// Remembers whether the section is folded.
    let key: String
    var reset: (() -> Void)?
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @AppStorage private var isFolded: Bool
    @State private var hovers = false

    init(_ title: String, key: String, reset: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.key = key
        self.reset = reset
        self.content = content()
        _isFolded = AppStorage(wrappedValue: false, "folded.\(key)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button { withAnimation(.quick) { isFolded.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text(title).font(.section).foregroundStyle(theme.ink)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(theme.quiet)
                            .rotationEffect(.degrees(isFolded ? -90 : 0)).opacity(hovers || isFolded ? 1 : 0.6)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(tr(isFolded ? "Folded" : "Open", in: "section"))
                if let reset {
                    Button(action: reset) {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .medium)).foregroundStyle(theme.quiet).frame(width: 24, height: 24).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(tr("Put these back"))
                    .accessibilityLabel(tr("Put these back"))
                }
            }
            .frame(height: Metric.row)
            .onHover { hovers = $0 }
            if !isFolded { Group { content }.belongsAbove() }
        }
        .padding(.top, 8).padding(.bottom, 16)
    }
}

/// Titles a list. The button that adds to it shows while the pointer is on the title.
struct GroupLabel: View {
    let text: String
    let hint: String
    let add: (() -> Void)?
    @Environment(\.theme) private var theme
    @State private var hovers = false
    init(_ text: String, hint: String = "", add: (() -> Void)? = nil) { self.text = text; self.hint = hint; self.add = add }

    var body: some View {
        HStack(spacing: 0) {
            Text(text).font(.section).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let add {
                Button(action: add) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.ink).frame(width: 24, height: 24).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opacity(hovers ? 1 : 0)
                .help(hint)
                .accessibilityLabel(hint)
            }
        }
        .padding(.trailing, 2)
        .frame(height: Metric.row)
        .contentShape(.rect)
        .onHover { hovers = $0 }
        .padding(.top, 24)
    }
}

// MARK: Colour

/// Lends the system's colour panel to whichever swatch was clicked last.
private final class ColorDesk: NSObject {
    static let shared = ColorDesk()
    private var apply: ((String) -> Void)?

    func open(_ hex: String, _ apply: @escaping (String) -> Void) {
        let panel = NSColorPanel.shared
        // Setting the colour calls the old owner's action, so it goes first.
        self.apply = nil
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(Color(hex: hex))
        panel.setTarget(self)
        panel.setAction(#selector(changed))
        self.apply = apply
        panel.orderFront(nil)
    }
    @objc private func changed(_ panel: NSColorPanel) { apply?(Color(panel.color).hex) }
}

struct Swatch: View {
    let name: String
    /// Nil while there is no colour yet.
    let hex: String?
    /// Where the colour panel starts from then.
    var start = "808080"
    let set: (String) -> Void
    @Environment(\.theme) private var theme
    @State private var hovers = false

    var body: some View {
        Button { ColorDesk.shared.open(hex ?? start, set) } label: {
            RoundedRectangle(cornerRadius: Metric.corner).fill(hex.map { Color(hex: $0) } ?? theme.wash)
                .strokeBorder(theme.ink.opacity(hovers ? 0.5 : hex == nil ? 0 : 0.18), lineWidth: 1)
                .overlay { if hex == nil { Image(systemName: "eyedropper").font(.system(size: 11)).foregroundStyle(theme.quiet) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovers = $0 }
        .help(name)
        .accessibilityLabel(name)
        .accessibilityValue(hex ?? "")
    }
}

// MARK: Type

/// Chooses a typeface from the app's own faces or from every family on this Mac, each shown in itself.
struct FontRow: View {
    let name: String
    let item: WordItem
    let choose: (_ family: String?, _ face: WordItem.Face) -> Void
    @State private var isOpen = false

    private var current: String { item.family ?? tr(item.face.rawValue.capitalized) }

    var body: some View {
        Button { isOpen.toggle() } label: {
            BarLabel(name: name, value: current, font: item.family.map { .custom($0, size: 13) } ?? Self.font(item.face))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isOpen, arrowEdge: .leading) { FontList(item: item) { choose($0, $1); isOpen = false } }
        .accessibilityLabel(name)
        .accessibilityValue(current)
    }

    static func font(_ face: WordItem.Face) -> Font {
        switch face {
        case .sans: .body13
        case .wide: .body13.width(.expanded)
        case .condensed: .body13.width(.condensed)
        case .serif: .system(size: 13, design: .serif)
        case .rounded: .system(size: 13, design: .rounded)
        }
    }
}

private struct FontList: View {
    let item: WordItem
    let choose: (String?, WordItem.Face) -> Void
    @State private var search = ""
    @FocusState private var isSearching: Bool
    private static let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

    /// Families are also found by the name they have in the reader's language.
    private static let names = Dictionary(uniqueKeysWithValues: families.map { ($0, NSFontManager.shared.localizedName(forFamily: $0, face: nil)) })
    private var found: [String] {
        search.isEmpty ? Self.families : Self.families.filter { $0.localizedStandardContains(search) || Self.names[$0]!.localizedStandardContains(search) }
    }

    /// Fonts of symbols would spell their own names in pictures.
    private static func isPictorial(_ family: String) -> Bool {
        guard let font = NSFont(name: family, size: 14) ?? NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 14) else { return false }
        return CTFontGetSymbolicTraits(font).rawValue >> 28 == CTFontStylisticClass.classSymbolic.rawValue >> 28
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField(tr("Search fonts"), text: $search).textFieldStyle(.plain).font(.body13).focused($isSearching)
                    .onSubmit { if let first = found.first { choose(first, item.face) } }
            }
            .padding(.horizontal, 12).frame(height: 36)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if search.isEmpty {
                            ForEach(WordItem.Face.allCases, id: \.self) { face in
                                line(tr(face.rawValue.capitalized), FontRow.font(face), isOn: item.family == nil && item.face == face) { choose(nil, face) }
                            }
                            Divider().padding(.vertical, 6).padding(.horizontal, 12)
                        }
                        ForEach(found, id: \.self) { family in
                            line(Self.names[family]!, Self.isPictorial(family) ? .body13 : .custom(family, size: 14), isOn: item.family == family) { choose(family, item.face) }.id(family)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .onAppear {
                    isSearching = true
                    if let family = item.family { reader.scrollTo(family, anchor: .center) }
                }
            }
        }
        .frame(width: 264, height: 380)
    }

    private func line(_ text: String, _ font: Font, isOn: Bool, action: @escaping () -> Void) -> some View { FontLine(text: text, font: font, isOn: isOn, action: action) }
}

private struct FontLine: View {
    let text: String, font: Font, isOn: Bool
    let action: () -> Void
    @State private var hovers = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).opacity(isOn ? 1 : 0).frame(width: 14)
                Text(text).font(font).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: Metric.row).frame(maxWidth: .infinity)
            .background(.primary.opacity(hovers ? 0.08 : 0), in: .rect(cornerRadius: Metric.corner))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { hovers = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Nine places in the picture. The ring marks the one a text is at.
struct PlacePicker: View {
    let x: Float, y: Float
    let set: (Float, Float) -> Void
    @Environment(\.theme) private var theme
    static let columns: [Float] = [0.05, 0.5, 0.95], rows: [Float] = [0.115, 0.5, 0.9]
    private static func name(_ column: Float, _ row: Float) -> String {
        let across = column < 0.3 ? tr("Left", in: "place") : column > 0.7 ? tr("Right", in: "place") : tr("Centre", in: "place")
        return (row < 0.3 ? tr("Top", in: "place") : row > 0.7 ? tr("Bottom", in: "place") : tr("Middle", in: "place")) + ", " + across
    }

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Self.rows, id: \.self) { row in
                GridRow {
                    ForEach(Self.columns, id: \.self) { column in
                        let isHere = abs(x - column) < 0.03 && abs(y - row) < 0.04
                        Button { set(column, row) } label: {
                            Circle().fill(isHere ? theme.ink : theme.mark).frame(width: isHere ? 8 : 4, height: isHere ? 8 : 4)
                                .frame(width: 48, height: 26)
                        }
                        .buttonStyle(.list())
                        .accessibilityLabel(Self.name(column, row))
                        .accessibilityAddTraits(isHere ? .isSelected : [])
                    }
                }
            }
        }
        .fixedSize()
        .animation(.quick, value: x)
        .animation(.quick, value: y)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Place"))
    }
}

/// As wide as its content wants to be, up to a limit. A frame with a maximum width would always take the whole of it.
struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(ProposedViewSize(width: min(width, proposal.width ?? width), height: proposal.height))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

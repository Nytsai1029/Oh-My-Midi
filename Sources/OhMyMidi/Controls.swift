import OMMCore
import OMMRender
import SwiftUI

/// The whole row is the handle: drag anywhere along it. A patched row shows a dot where the music is holding the value.
struct ValueRow: View {
    let name: String
    let range: ClosedRange<Float>
    let standard: Float
    @Binding var value: Float
    var format: (Float) -> String = ValueRow.plain
    var live: ((SignalFrame) -> Float)?
    var isTarget = false

    @Environment(\.theme) private var theme
    @State private var hovers = false
    @State private var isDragging = false

    static func plain(_ v: Float) -> String { abs(v) >= 9.95 ? String(format: "%.0f", v) : String(format: "%.2f", v) }
    private var share: CGFloat { CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(name).foregroundStyle(theme.ink)
                    Spacer()
                    Text(format(value)).monospacedDigit().foregroundStyle(theme.quiet).opacity(hovers || isDragging ? 1 : 0)
                }
                .font(.body13)
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.faint).frame(height: 2)
                    Capsule().fill(theme.ink.opacity(0.75)).frame(width: max(0, width * share), height: 2)
                    if let live { LiveDot(width: width, range: range, value: live) }
                    Circle().fill(theme.ink)
                        .frame(width: isDragging ? 12 : 8, height: isDragging ? 12 : 8)
                        .offset(x: width * share - (isDragging ? 6 : 4))
                }
                .frame(height: 12)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if !isDragging {
                    // A plain click on the label should not move the value; a click on the line should.
                    guard abs(drag.translation.width) > 2 || drag.startLocation.y > 18 else { return }
                    isDragging = true
                }
                let t = Float(min(1, max(0, drag.location.x / width)))
                value = range.lowerBound + t * (range.upperBound - range.lowerBound)
            }.onEnded { _ in isDragging = false })
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = standard })
        }
        .frame(height: 36)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.ink.opacity(isTarget ? 0.12 : hovers ? 0.045 : 0), in: .rect(cornerRadius: Metric.corner))
        .onHover { hovers = $0 }
        .animation(.quick, value: isTarget)
        .animation(.quick, value: isDragging)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? step : -step)))
        }
    }
}

private struct LiveDot: View {
    let width: CGFloat
    let range: ClosedRange<Float>
    let value: (SignalFrame) -> Float
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let t = CGFloat((value(model.clock.signals) - range.lowerBound) / (range.upperBound - range.lowerBound))
        Circle().fill(theme.accent).frame(width: 8, height: 8).offset(x: width * min(1, max(0, t)) - 4)
    }
}

/// A set of words, one of them chosen.
struct ChoiceRow: View {
    let name: String
    let options: [String]
    @Binding var selection: Int
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.body13).foregroundStyle(theme.ink).padding(.horizontal, 8)
            Flow(spacing: 0) {
                ForEach(options.indices, id: \.self) { index in
                    Button(options[index]) { selection = index }
                        .buttonStyle(WordChoiceStyle(isOn: index == selection))
                        .accessibilityAddTraits(index == selection ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct WordChoiceStyle: ButtonStyle {
    let isOn: Bool
    @Environment(\.theme) private var theme
    @State private var hovers = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body13.weight(isOn ? .semibold : .regular))
            .foregroundStyle(isOn ? theme.ground : theme.quiet)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(isOn ? theme.ink : theme.ink.opacity(hovers ? 0.07 : 0), in: .rect(cornerRadius: Metric.corner))
            .contentShape(.rect)
            .onHover { hovers = $0 }
            .animation(.quick, value: isOn)
    }
}

/// Wraps its children onto as many lines as they need.
struct Flow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = [([], 0, 0)]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let last = rows.count - 1
            let extended = rows[last].width + (rows[last].items.isEmpty ? 0 : spacing) + size.width
            if extended > width, !rows[last].items.isEmpty {
                rows.append(([index], size.width, size.height))
            } else {
                rows[last].items.append(index)
                rows[last].width = extended
                rows[last].height = max(rows[last].height, size.height)
            }
        }
        return rows
    }
}

struct SwitchRow: View {
    let name: String
    @Binding var isOn: Bool
    @Environment(\.theme) private var theme
    @State private var hovers = false

    var body: some View {
        Button { withAnimation(.settle) { isOn.toggle() } } label: {
            HStack {
                Text(name).font(.body13).foregroundStyle(isOn ? theme.ink : theme.quiet)
                Spacer()
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? theme.ink : theme.faint).frame(width: 30, height: 18)
                    Circle().fill(isOn ? theme.ground : theme.ink.opacity(0.6)).frame(width: 12, height: 12).padding(.horizontal, 3)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(theme.ink.opacity(hovers ? 0.045 : 0), in: .rect(cornerRadius: Metric.corner))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovers = $0 }
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(tr(isOn ? "On" : "Off"))
    }
}

struct GroupLabel: View {
    let text: String
    @Environment(\.theme) private var theme
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.small).foregroundStyle(theme.quiet).padding(.horizontal, 8).padding(.top, 24).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

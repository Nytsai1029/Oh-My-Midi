import SwiftUI

/// A mark that moves with the music. It moves its own layer, because a SwiftUI view that changes on every frame lays the whole window out again.
struct Follower: NSViewRepresentable {
    var color = Color.clear
    var radius: CGFloat = 0
    /// Shown as far as the mark reaches, at two pixels per point.
    var image: CGImage?
    let place: (Clock) -> CGRect
    @Environment(AppModel.self) private var model

    init(color: Color = .clear, radius: CGFloat = 0, image: CGImage? = nil, place: @escaping (Clock) -> CGRect) {
        self.color = color
        self.radius = radius
        self.image = image
        self.place = place
    }

    func makeNSView(context: Context) -> FollowerView { FollowerView(clock: model.clock) }
    func updateNSView(_ view: FollowerView, context: Context) {
        view.place = place
        view.show(NSColor(color).cgColor, radius: radius, image: image, isAnimated: context.transaction.animation != nil)
        view.follow()
    }
}

final class FollowerView: NSView {
    var place: (Clock) -> CGRect = { _ in .zero }
    private let clock: Clock
    private let mark = CALayer(), picture = CALayer()

    init(clock: Clock) {
        self.clock = clock
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(mark)
        mark.addSublayer(picture)
        mark.masksToBounds = true
        clock.followers.add(self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ color: CGColor, radius: CGFloat, image: CGImage?, isAnimated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isAnimated, let old = mark.presentation()?.backgroundColor, old != color {
            // Keeps step with the panels around it when the look changes.
            let change = CASpringAnimation(perceptualDuration: 0.55, bounce: 0)
            change.keyPath = "backgroundColor"
            change.fromValue = old
            mark.add(change, forKey: "color")
        }
        mark.backgroundColor = color
        mark.cornerRadius = radius
        picture.contents = image
        if let image { picture.frame = CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2) }
        CATransaction.commit()
    }

    func follow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.frame = place(clock)
        CATransaction.commit()
    }
}

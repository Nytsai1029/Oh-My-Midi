import AppKit
import OMMRender
import QuartzCore
import SwiftUI

/// The picture. Draws straight to a Metal layer from the display's own refresh callback.
struct CanvasView: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> MetalCanvas { MetalCanvas(model: model) }
    func updateNSView(_ view: MetalCanvas, context: Context) {}
}

final class MetalCanvas: NSView {
    private let model: AppModel
    private let metalLayer = CAMetalLayer()
    var renderer = Renderer()
    private var link: CADisplayLink?
    private var last = 0.0
    private var drawnSize = CGSize.zero, repeats = 0
    private let inFlight = DispatchSemaphore(value: 3)
    private var cost = 0.004
    private var isSlow = false
    private var draggedWord: WordItem.Kind?
    private var wordPoint = CGPoint.zero
    /// Where the mouse was last while it moves the piano's camera, and how far it has gone.
    private var grip: (point: CGPoint, travel: CGFloat)?

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer = metalLayer
        layerContentsRedrawPolicy = .never
        metalLayer.device = RenderContext.shared.device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Visualization")
        model.shownInk = { [weak self] in self?.renderer.copyInk() }
        // A new look cuts in instead of opening as a circle. Zero would make this a still.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { renderer.transition = 0.001 }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// The harness never makes the window active.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { Inspector.isActive }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard let window else { return }
        // An empty unified toolbar gives a 52 pt title bar, which centres the window buttons on the top row.
        if window.toolbar == nil {
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
        }
        let link = displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
        resizeDrawable()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeDrawable()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeDrawable()
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private func resizeDrawable() {
        let size = CGSize(width: max(16, (bounds.width * scale).rounded()), height: max(16, (bounds.height * scale).rounded()))
        metalLayer.contentsScale = scale
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
    }

    @objc private func step(_ link: CADisplayLink) {
        guard window?.occlusionState.contains(.visible) == true || Inspector.isActive else {
            repeats = 0
            return
        }
        guard inFlight.wait(timeout: .now()) == .success else { return }
        let host = link.targetTimestamp
        let dt = last == 0 ? 1.0 / 60 : min(0.1, max(0, host - last))
        last = host
        let headroom = Float(window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        let input = model.frame(at: host, dt: dt, scale: Float(scale), headroom: headroom)
        // The system may drop a frame, so a finished picture is sent several times before the canvas rests.
        repeats = drawnSize == metalLayer.drawableSize && renderer.wouldRepeat(input) ? repeats + 1 : 0
        guard repeats <= 30 else {
            inFlight.signal()
            return
        }
        guard let drawable = metalLayer.nextDrawable(), let commands = RenderContext.shared.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        drawnSize = metalLayer.drawableSize
        renderer.draw(input, to: drawable.texture, commands: commands, output: .display)
        commands.addCompletedHandler { [weak self] buffer in
            let spent = buffer.gpuEndTime - buffer.gpuStartTime
            self?.inFlight.signal()
            DispatchQueue.main.async { self?.pace(spent) }
        }
        commands.present(drawable)
        commands.commit()
        if input.look.scene == .lab, model.labError != renderer.labError { model.labError = renderer.labError }
    }

    /// Drops a ProMotion display to 60 frames when a scene cannot hold 120, since a steady 60 looks better than a ragged 90.
    private func pace(_ spent: Double) {
        cost += (spent - cost) * 0.05
        Inspector.gpuCost = cost
        let slow = isSlow ? cost > 0.0052 : cost > 0.0072
        guard slow != isSlow else { return }
        isSlow = slow
        link?.preferredFrameRateRange = slow ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60) : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    }

    // MARK: Moving words by hand

    private func word(at event: NSEvent) -> WordItem.Kind? {
        let p = convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)
        return model.look.words.filter(\.isOn).map(\.kind).first { renderer.wordFrame($0)?.contains(point) == true }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        draggedWord = word(at: event)
        wordPoint = event.locationInWindow
        if draggedWord != nil { model.panel = .adjust; model.tab = .words; model.openWord = draggedWord }
        if draggedWord == nil, event.clickCount == 2 { window?.toggleFullScreen(nil) }
        grip = draggedWord == nil && model.look.scene.isReal ? (event.locationInWindow, 0) : nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let kind = draggedWord else { return moveCamera(with: event) }
        let point = event.locationInWindow, last = wordPoint
        wordPoint = point
        model.edit { look in
            guard let index = look.words.firstIndex(where: { $0.kind == kind }) else { return }
            renderer.move(&look.words[index], by: CGSize(width: (point.x - last.x) / bounds.width, height: (last.y - point.y) / bounds.height))
        }
    }

    override func mouseUp(with event: NSEvent) {
        draggedWord = nil
        if let grip, grip.travel > 4 { NSCursor.arrow.set() }
        grip = nil
    }

    // MARK: Moving the piano's camera by hand

    private func moveCamera(with event: NSEvent) {
        guard let last = grip else { return }
        let point = event.locationInWindow, across = Float(point.x - last.point.x), down = Float(last.point.y - point.y)
        let travel = last.travel + CGFloat(hypot(across, down))
        grip = (point, travel)
        // A click that slips should not move anything.
        guard travel > 4 else { return }
        if last.travel <= 4 { Darkroom.shared.warm(); NSCursor.closedHand.set() }
        if event.modifierFlags.contains(.option) { camera { $0.slide(-across / Float(self.bounds.height), down / Float(self.bounds.height)) } }
        else { camera { $0.orbit(-across * 0.3, down * 0.3) } }
    }

    private func camera(_ move: (inout PianoCamera) -> Void) {
        model.edit { look in
            var camera = look.standpoint
            move(&camera)
            look.camera = camera
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard model.look.scene.isReal, event.scrollingDeltaY != 0 else { return super.scrollWheel(with: event) }
        let step = Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.004 : 0.06)
        camera { $0.zoom(exp(-step)) }
    }

    override func magnify(with event: NSEvent) {
        guard model.look.scene.isReal else { return super.magnify(with: event) }
        camera { $0.zoom(exp(-Float(event.magnification))) }
    }
}

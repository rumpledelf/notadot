import AppKit

// CALayer stores fixed CGColors. Resolve semantic colours in the view's appearance
// whenever it draws, including after moving into a window or switching appearance.
private func updateSurface(_ view: NSView, fill: NSColor?, border: NSColor?) {
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
        view.layer?.backgroundColor = fill?.cgColor
        view.layer?.borderColor = border?.cgColor
    }
}

class SurfaceView: NSView {
    var surfaceColor: NSColor? { didSet { needsDisplay = true } }
    var surfaceBorderColor: NSColor? { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateSurface(self, fill: surfaceColor, border: surfaceBorderColor) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

final class SurfaceStackView: NSStackView {
    var surfaceColor: NSColor? { didSet { needsDisplay = true } }
    var surfaceBorderColor: NSColor? { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateSurface(self, fill: surfaceColor, border: surfaceBorderColor) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// A padded, rounded paragraph box. NSTextView's own backgrounds only cover the glyphs,
/// and NSTextBlock's default background is square, so draw the fill here.
final class BubbleBlock: NSTextBlock {
    var radius: CGFloat = 14
    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView, characterRange: NSRange, layoutManager: NSLayoutManager) {
        let left = width(for: .margin, edge: .minX), top = width(for: .margin, edge: .minY)
        let rect = NSRect(x: frameRect.minX + left, y: frameRect.minY + top,
                          width: frameRect.width - left - width(for: .margin, edge: .maxX),
                          height: frameRect.height - top - width(for: .margin, edge: .maxY))
        controlView.effectiveAppearance.performAsCurrentDrawingAppearance {
            (backgroundColor ?? .clear).setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
    }
}

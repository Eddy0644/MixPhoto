import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

enum CanvasEditing {
    /// Positive insets add canvas pixels. Changing the origin never changes a layer's native size.
    static func resize(_ draft: inout CollageDraft, insets: UIEdgeInsets) {
        let oldSize = CGSize(width: usableLength(draft.canvasSize.width), height: usableLength(draft.canvasSize.height))
        let horizontal = resizeAxis(oldSize.width, leading: insets.left, trailing: insets.right)
        let vertical = resizeAxis(oldSize.height, leading: insets.top, trailing: insets.bottom)
        let newSize = CGSize(width: horizontal.length, height: vertical.length)
        guard draft.canvasSize != newSize || horizontal.shift != 0 || vertical.shift != 0 else { return }

        let scaleX = oldSize.width / newSize.width
        let scaleY = oldSize.height / newSize.height
        let offsetX = horizontal.shift / newSize.width
        let offsetY = vertical.shift / newSize.height
        func rebase(_ center: CGPoint) -> CGPoint {
            CGPoint(x: center.x * scaleX + offsetX, y: center.y * scaleY + offsetY)
        }

        for index in draft.cells.indices {
            let rect = draft.cells[index].rect
            draft.cells[index].rect = CGRect(origin: rebase(rect.origin),
                                             size: CGSize(width: rect.width * scaleX, height: rect.height * scaleY))
        }
        for index in draft.imageLayers.indices {
            draft.imageLayers[index].center = rebase(draft.imageLayers[index].center)
        }
        for index in draft.textLayers.indices {
            if oldSize.width != newSize.width, draft.textLayers[index].wrapWidth == nil {
                draft.textLayers[index].wrapWidth = CollageTextRenderer.wrappingWidth(of: draft.textLayers[index], canvasSize: oldSize)
            }
            draft.textLayers[index].center = rebase(draft.textLayers[index].center)
        }
        draft.canvasSize = newSize
    }

    private static let minLength: CGFloat = 64
    private static let maxLength: CGFloat = 32_768

    private static func usableLength(_ length: CGFloat) -> CGFloat {
        length.isFinite && length > 0 ? length : minLength
    }

    private static func usableInset(_ inset: CGFloat) -> CGFloat {
        inset.isFinite ? min(maxLength, max(-maxLength, inset)) : 0
    }

    private static func resizeAxis(_ original: CGFloat, leading: CGFloat, trailing: CGFloat) -> (length: CGFloat, shift: CGFloat) {
        let start = usableInset(leading), end = usableInset(trailing)
        let requested = original + start + end
        let length = min(maxLength, max(minLength, requested))
        guard length != requested else { return (length, start) }

        // Trim only insets pushing past the limit; distribute excess so symmetric edits stay centered.
        let direction: CGFloat = requested > length ? 1 : -1
        let startShare = max(0, direction * start)
        let total = startShare + max(0, direction * end)
        guard startShare > 0 else { return (length, start) }
        let trimmed = min(total, abs(requested - length))
        return (length, start - direction * trimmed * (startShare / total))
    }
}

struct TransformSelectionGeometry: Equatable {
    enum Handle: String, CaseIterable {
        case topLeft = "top-left", topRight = "top-right"
        case bottomRight = "bottom-right", bottomLeft = "bottom-left"
        case rotation

        var label: String {
            switch self {
            case .topLeft: return "左上角缩放"
            case .topRight: return "右上角缩放"
            case .bottomRight: return "右下角缩放"
            case .bottomLeft: return "左下角缩放"
            case .rotation: return "旋转"
            }
        }
    }

    static let touchSize: CGFloat = 44
    private static let rotationClearance: CGFloat = 34
    let size: CGSize
    private let rotation: CGAffineTransform

    init(size: CGSize, angle: Double) {
        self.size = CGSize(width: size.width.isFinite ? max(0, size.width) : 0,
                           height: size.height.isFinite ? max(0, size.height) : 0)
        rotation = CGAffineTransform(rotationAngle: angle.isFinite ? CGFloat(angle) : 0)
    }

    func offset(of handle: Handle) -> CGPoint {
        let x = size.width / 2, y = size.height / 2
        let point: CGPoint
        switch handle {
        case .topLeft: point = CGPoint(x: -x, y: -y)
        case .topRight: point = CGPoint(x: x, y: -y)
        case .bottomRight: point = CGPoint(x: x, y: y)
        case .bottomLeft: point = CGPoint(x: -x, y: y)
        case .rotation: point = CGPoint(x: 0, y: y + Self.rotationClearance)
        }
        return point.applying(rotation)
    }

    var lowerEdge: CGPoint { CGPoint(x: 0, y: size.height / 2).applying(rotation) }

    var footprint: CGSize {
        let rotationHandle = offset(of: .rotation)
        let cornerWidth = abs(rotation.a) * size.width + abs(rotation.c) * size.height
        let cornerHeight = abs(rotation.b) * size.width + abs(rotation.d) * size.height
        return CGSize(width: max(cornerWidth, abs(rotationHandle.x) * 2) + Self.touchSize,
                      height: max(cornerHeight, abs(rotationHandle.y) * 2) + Self.touchSize)
    }

    func hitsOutline(at offset: CGPoint) -> Bool {
        let point = offset.applying(rotation.inverted())
        let x = abs(point.x) - size.width / 2
        let y = abs(point.y) - size.height / 2
        let tolerance: CGFloat = 5
        return max(x, y) <= tolerance && max(x, y) >= -tolerance
    }

    /// Project the window-space finger displacement onto the corner's outward axis. Using the
    /// displayed radius (not the touch-down radius) makes the entire 44-point target behave alike.
    static func scaleDelta(from previous: CGPoint, to current: CGPoint, center: CGPoint, corner: CGPoint) -> CGFloat {
        let x = corner.x - center.x, y = corner.y - center.y
        let radius = hypot(x, y)
        guard radius > 0.000001 else { return 1 }
        let outward = (current.x - previous.x) * (x / radius) + (current.y - previous.y) * (y / radius)
        return max(0.000001, 1 + outward / radius)
    }

    static func rotationDelta(from previous: CGPoint, to current: CGPoint, center: CGPoint) -> Double {
        let x0 = previous.x - center.x, y0 = previous.y - center.y
        let x1 = current.x - center.x, y1 = current.y - center.y
        guard hypot(x0, y0) > 2, hypot(x1, y1) > 2 else { return 0 }
        return Double(atan2(x0 * y1 - y0 * x1, x0 * x1 + y0 * y1))
    }
}

/// Place the center in the editor workspace, outside the clipped content. The box owns its rotation;
/// only the five controls and the thin outline rail receive touches.
struct TransformSelectionBox: View {
    let size: CGSize
    let angle: Double
    let tint: Color
    let identifier: String
    let onMove: (CGSize) -> Void
    let onScale: (CGFloat) -> Void
    let onRotate: (Double) -> Void

    var body: some View {
        let geometry = TransformSelectionGeometry(size: size, angle: angle)
        let footprint = geometry.footprint
        TransformSelectionSurface(geometry: geometry, box: self)
            .frame(width: footprint.width, height: footprint.height)
    }
}

private struct TransformSelectionSurface: UIViewRepresentable {
    let geometry: TransformSelectionGeometry
    let box: TransformSelectionBox

    func makeUIView(context: Context) -> SelectionView { SelectionView() }

    func updateUIView(_ view: SelectionView, context: Context) {
        view.geometry = geometry
        view.tintColor = UIColor(box.tint)
        view.identifier = box.identifier
        view.onMove = box.onMove
        view.onScale = box.onScale
        view.onRotate = box.onRotate
    }
}

private final class SelectionView: UIView {
    typealias Handle = TransformSelectionGeometry.Handle
    var geometry = TransformSelectionGeometry(size: .zero, angle: 0) {
        didSet { if oldValue != geometry { setNeedsLayout() } }
    }
    var identifier = "" {
        didSet {
            guard oldValue != identifier else { return }
            for control in controls { control.accessibilityIdentifier = "\(identifier)-\(control.handle.rawValue)" }
        }
    }
    var onMove: (CGSize) -> Void = { _ in }
    var onScale: (CGFloat) -> Void = { _ in }
    var onRotate: (Double) -> Void = { _ in }

    private let outline = CAShapeLayer()
    private let underlay = CAShapeLayer()
    private let controls = Handle.allCases.map { SelectionHandleView(handle: $0) }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        isAccessibilityElement = false
        underlay.fillColor = nil
        underlay.strokeColor = UIColor.black.withAlphaComponent(0.7).cgColor
        underlay.lineWidth = 3.5
        underlay.lineJoin = .round
        outline.fillColor = nil
        outline.lineWidth = 1.5
        outline.lineJoin = .round
        layer.addSublayer(underlay)
        layer.addSublayer(outline)
        for control in controls {
            addSubview(control)
            let rotates = control.handle == .rotation
            control.adjust = { [weak self] increase in
                guard let self else { return }
                if rotates {
                    self.onRotate(increase ? .pi / 36 : -.pi / 36)
                } else {
                    self.onScale(increase ? 1.1 : 1 / 1.1)
                }
            }
        }
        addGestureRecognizer(SelectionDrag(target: nil, action: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        outline.strokeColor = tintColor.cgColor
    }

    var selectionCenter: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    func center(of handle: Handle) -> CGPoint { location(of: geometry.offset(of: handle)) }

    private func location(of offset: CGPoint) -> CGPoint {
        CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = TransformSelectionGeometry.touchSize
        for control in controls {
            let center = center(of: control.handle)
            control.frame = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        }
        let path = CGMutablePath()
        path.move(to: center(of: .topLeft))
        path.addLine(to: center(of: .topRight))
        path.addLine(to: center(of: .bottomRight))
        path.addLine(to: center(of: .bottomLeft))
        path.closeSubpath()
        path.move(to: location(of: geometry.lowerEdge))
        path.addLine(to: center(of: .rotation))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        underlay.frame = bounds
        outline.frame = bounds
        underlay.path = path
        outline.path = path
        CATransaction.commit()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha >= 0.01, isUserInteractionEnabled else { return nil }
        return hitTarget(at: point)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        hitTarget(at: point) != nil
    }

    private func hitTarget(at point: CGPoint) -> UIView? {
        guard bounds.contains(point) else { return nil }
        // Small or steeply rotated boxes can overlap their 44-point targets. Prefer the nearest dot.
        var nearest: SelectionHandleView?
        var bestDistance = CGFloat.infinity
        for control in controls where control.frame.contains(point) {
            let dx = control.center.x - point.x, dy = control.center.y - point.y
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                nearest = control
                bestDistance = distance
            }
        }
        if let nearest { return nearest }
        let offset = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY)
        return geometry.hitsOutline(at: offset) ? self : nil
    }
}

private final class SelectionHandleView: UIView {
    let handle: TransformSelectionGeometry.Handle
    var adjust: (Bool) -> Void = { _ in }
    private let marker = UIImageView()

    init(handle: TransformSelectionGeometry.Handle) {
        self.handle = handle
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = handle.label
        marker.backgroundColor = .white
        marker.layer.borderWidth = 1
        marker.layer.borderColor = UIColor.black.withAlphaComponent(0.6).cgColor
        if handle == .rotation {
            marker.image = UIImage(systemName: "arrow.clockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12))
            marker.tintColor = .black
            marker.contentMode = .center
        }
        addSubview(marker)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let diameter: CGFloat = handle == .rotation ? 20 : 12
        marker.frame = CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                              width: diameter, height: diameter)
        marker.layer.cornerRadius = diameter / 2
    }

    override func accessibilityIncrement() { adjust(true) }
    override func accessibilityDecrement() { adjust(false) }
}

private final class SelectionDrag: UIGestureRecognizer {
    private var touch: UITouch?
    private var handle: TransformSelectionGeometry.Handle?
    private weak var sampleWindow: UIWindow?
    private var previous = CGPoint.zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, let start = touches.first, let window = view?.window else {
            for extra in touches { ignore(extra, for: event) }
            return
        }
        touch = start
        handle = (start.view as? SelectionHandleView)?.handle
        sampleWindow = window
        previous = start.location(in: window)
        for extra in touches where extra !== start { ignore(extra, for: event) }
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        deliver(touch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        deliver(touch)
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        state = .cancelled
    }

    override func reset() {
        super.reset()
        touch = nil
        handle = nil
        sampleWindow = nil
    }

    private func deliver(_ touch: UITouch) {
        guard let selection = view as? SelectionView, let window = selection.window else { return }
        let current = touch.location(in: window)
        let before = previous
        previous = current // Always consume the sample, including updates the model clamps.
        guard sampleWindow === window else { sampleWindow = window; return }
        guard before != current else { return }
        state = .changed
        if let handle {
            let center = selection.convert(selection.selectionCenter, to: window)
            if handle == .rotation {
                let delta = TransformSelectionGeometry.rotationDelta(from: before, to: current, center: center)
                if delta != 0 { selection.onRotate(delta) }
            } else {
                let corner = selection.convert(selection.center(of: handle), to: window)
                let factor = TransformSelectionGeometry.scaleDelta(from: before, to: current, center: center, corner: corner)
                if factor != 1 { selection.onScale(factor) }
            }
        } else {
            selection.onMove(CGSize(width: current.x - before.x, height: current.y - before.y))
        }
    }
}

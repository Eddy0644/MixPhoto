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

    /// Clamp the shared factor before moving the origin so neither axis can shift the center.
    static func scaledMaskRect(_ rect: CGRect, by factor: CGFloat) -> CGRect {
        let width = rect.size.width, height = rect.size.height
        guard width.isFinite, width > 0, height.isFinite, height > 0, factor.isFinite, factor > 0 else { return rect }
        let range = CollageGeometry.maskSizeRange
        let lower = max(range.lowerBound / width, range.lowerBound / height)
        let upper = min(range.upperBound / width, range.upperBound / height)
        let applied = min(upper, max(lower, factor))
        guard applied != 1 else { return rect }
        let newWidth = width * applied, newHeight = height * applied
        return CGRect(x: rect.midX - newWidth / 2, y: rect.midY - newHeight / 2,
                      width: newWidth, height: newHeight)
    }

    /// The delta is in native canvas pixels along screen axes, before undoing the mask's rotation.
    static func resizedMaskRect(_ rect: CGRect, edge: TransformSelectionGeometry.Handle, delta: CGSize,
                                canvas: CGSize, angle: Double) -> CGRect {
        guard canvas.width.isFinite, canvas.width > 0, canvas.height.isFinite, canvas.height > 0,
              delta.width.isFinite, delta.height.isFinite, angle.isFinite else { return rect }
        let edgeAxis: (Bool, CGFloat)
        switch edge {
        case .edgeLeft: edgeAxis = (true, -1)
        case .edgeRight: edgeAxis = (true, 1)
        case .edgeTop: edgeAxis = (false, -1)
        case .edgeBottom: edgeAxis = (false, 1)
        default: return rect
        }
        let (horizontal, direction) = edgeAxis

        let rotation = CGAffineTransform(rotationAngle: CGFloat(angle))
        let local = CGPoint(x: delta.width, y: delta.height).applying(rotation.inverted())
        let motion = horizontal ? local.x : local.y
        guard motion != 0 else { return rect }
        let axis = horizontal ? canvas.width : canvas.height
        let length = horizontal ? rect.size.width : rect.size.height
        let range = CollageGeometry.maskSizeRange
        let resized = min(range.upperBound, max(range.lowerBound, length + direction * motion / axis))
        guard resized != length else { return rect }

        // Half the applied edge motion shifts the center; the opposite edge stays fixed.
        let shift = direction * (resized - length) * axis / 2
        let centerDelta = (horizontal ? CGPoint(x: shift, y: 0) : CGPoint(x: 0, y: shift)).applying(rotation)
        let width = horizontal ? resized : rect.size.width
        let height = horizontal ? rect.size.height : resized
        return CGRect(x: rect.midX + centerDelta.x / canvas.width - width / 2,
                      y: rect.midY + centerDelta.y / canvas.height - height / 2, width: width, height: height)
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
        case edgeLeft = "edge-left", edgeRight = "edge-right"
        case edgeTop = "edge-top", edgeBottom = "edge-bottom"
        case rotation

        var isEdge: Bool {
            switch self {
            case .edgeLeft, .edgeRight, .edgeTop, .edgeBottom: return true
            default: return false
            }
        }

        var label: String {
            switch self {
            case .topLeft: return "左上角缩放"
            case .topRight: return "右上角缩放"
            case .bottomRight: return "右下角缩放"
            case .bottomLeft: return "左下角缩放"
            case .edgeLeft: return "左边调整宽度"
            case .edgeRight: return "右边调整宽度"
            case .edgeTop: return "上边调整高度"
            case .edgeBottom: return "下边调整高度"
            case .rotation: return "旋转"
            }
        }
    }

    static let touchSize: CGFloat = 44
    private static let rotationClearance: CGFloat = 34
    private static let handles = Handle.allCases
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
        case .edgeLeft: point = CGPoint(x: -x, y: 0)
        case .edgeRight: point = CGPoint(x: x, y: 0)
        case .edgeTop: point = CGPoint(x: 0, y: -y)
        case .edgeBottom: point = CGPoint(x: 0, y: y)
        case .rotation: point = CGPoint(x: 0, y: y + Self.rotationClearance)
        }
        return point.applying(rotation)
    }

    var lowerEdge: CGPoint { offset(of: .edgeBottom) }

    var footprint: CGSize {
        let rotationHandle = offset(of: .rotation)
        let cornerWidth = abs(rotation.a) * size.width + abs(rotation.c) * size.height
        let cornerHeight = abs(rotation.b) * size.width + abs(rotation.d) * size.height
        return CGSize(width: max(cornerWidth, abs(rotationHandle.x) * 2) + Self.touchSize,
                      height: max(cornerHeight, abs(rotationHandle.y) * 2) + Self.touchSize)
    }

    func hitHandle(at point: CGPoint, includesEdges: Bool) -> Handle? {
        let radius = Self.touchSize / 2
        var nearest: Handle?
        var bestDistance = CGFloat.infinity
        for handle in Self.handles where includesEdges || !handle.isEdge {
            let center = offset(of: handle)
            let dx = point.x - center.x, dy = point.y - center.y
            guard abs(dx) <= radius, abs(dy) <= radius else { continue }
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                nearest = handle
                bestDistance = distance
            }
        }
        return nearest
    }

    func hitsBody(at offset: CGPoint, interactionPath: CGPath? = nil) -> Bool {
        let point = offset.applying(rotation.inverted())
        let distance = max(abs(point.x) - size.width / 2, abs(point.y) - size.height / 2)
        let rail: CGFloat = 5
        guard distance <= rail else { return false }
        // The outline remains interactive outside the optional screen-aligned interior path.
        return distance >= -rail || (interactionPath?.contains(offset) ?? true)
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

/// Place the center in the editor workspace, outside the clipped content. The native surface
/// receives touches inside the rotated box and on its visible controls only.
struct TransformSelectionBox: View {
    let size: CGSize
    let angle: Double
    let tint: Color
    let identifier: String
    /// Incremental window-space displacement; the editor converts it to native canvas pixels.
    var onResizeEdge: ((TransformSelectionGeometry.Handle, CGSize) -> Void)? = nil
    /// Restricts interior hits; path coordinates are relative to the center in unrotated screen axes.
    var interactionPath: Path? = nil
    let onMove: (CGSize) -> Void
    let onScale: (CGFloat) -> Void
    let onRotate: (Double) -> Void
    /// Previous/current centroids relative to the current selection center, in unrotated window axes.
    let onTransform: (CGPoint, CGPoint, CGFloat, Double) -> Void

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
        view.onResizeEdge = box.onResizeEdge
        view.interactionPath = box.interactionPath?.cgPath
        view.onMove = box.onMove
        view.onScale = box.onScale
        view.onRotate = box.onRotate
        view.onTransform = box.onTransform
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
            for (handle, control) in controls { control.accessibilityIdentifier = "\(identifier)-\(handle.rawValue)" }
        }
    }
    var onResizeEdge: ((Handle, CGSize) -> Void)? {
        didSet {
            let hidesEdges = onResizeEdge == nil
            guard hidesEdges != (oldValue == nil) else { return }
            for (handle, control) in controls where handle.isEdge { control.isHidden = hidesEdges }
        }
    }
    var interactionPath: CGPath?
    var onMove: (CGSize) -> Void = { _ in }
    var onScale: (CGFloat) -> Void = { _ in }
    var onRotate: (Double) -> Void = { _ in }
    var onTransform: (CGPoint, CGPoint, CGFloat, Double) -> Void = { _, _, _, _ in }

    private let outline = CAShapeLayer()
    private let underlay = CAShapeLayer()
    private var controls: [Handle: SelectionHandleView] = [:]

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = true
        isMultipleTouchEnabled = true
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
        controls.reserveCapacity(Handle.allCases.count)
        for handle in Handle.allCases {
            let control = SelectionHandleView(handle: handle)
            control.isHidden = handle.isEdge
            controls[handle] = control
            addSubview(control)
            control.adjust = { [weak self] increase in
                guard let self else { return }
                if handle == .rotation {
                    self.onRotate(increase ? .pi / 36 : -.pi / 36)
                } else if handle.isEdge {
                    guard let window = self.window, let resize = self.onResizeEdge else { return }
                    let center = self.convert(self.selectionCenter, to: window)
                    let edge = self.convert(self.center(of: handle), to: window)
                    let step: CGFloat = increase ? 0.2 : -0.2 // 10% of the full width or height.
                    resize(handle, CGSize(width: (edge.x - center.x) * step, height: (edge.y - center.y) * step))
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
        for (handle, control) in controls {
            let center = center(of: handle)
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
        let offset = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY)
        // Small or steeply rotated boxes can overlap their 44-point targets. Prefer the nearest dot.
        if let handle = geometry.hitHandle(at: offset, includesEdges: onResizeEdge != nil) { return controls[handle] }
        return geometry.hitsBody(at: offset, interactionPath: interactionPath) ? self : nil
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
    private struct Sample: Equatable {
        let first: CGPoint
        let second: CGPoint?
    }

    private var primary: UITouch?
    private var secondary: UITouch?
    private var handle: TransformSelectionGeometry.Handle?
    private weak var sampleWindow: UIWindow?
    private var previous: Sample?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let selection = view as? SelectionView, let window = selection.window else { return }
        let beginning = primary == nil
        if beginning {
            guard let start = touches.min(by: { $0.timestamp < $1.timestamp }) else { return }
            primary = start
            handle = (start.view as? SelectionHandleView)?.handle
        }
        var rebase = beginning
        for touch in touches where touch !== primary {
            if handle == nil, secondary == nil, touch.view === selection {
                secondary = touch
                rebase = true
            } else {
                ignore(touch, for: event)
            }
        }
        if rebase { rebaseSample(in: window) }
        if beginning { state = .began }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if includesTrackedTouch(touches) { deliverMovement() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard includesTrackedTouch(touches) else { return }
        deliverMovement()
        if let secondary, touches.contains(secondary) { self.secondary = nil }
        if let primary, touches.contains(primary) {
            self.primary = secondary
            secondary = nil
        }
        if primary == nil {
            state = .ended
        } else if let window = view?.window {
            rebaseSample(in: window)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if includesTrackedTouch(touches) { state = .cancelled }
    }

    override func reset() {
        super.reset()
        primary = nil
        secondary = nil
        handle = nil
        sampleWindow = nil
        previous = nil
    }

    private func includesTrackedTouch(_ touches: Set<UITouch>) -> Bool {
        if let primary, touches.contains(primary) { return true }
        if let secondary, touches.contains(secondary) { return true }
        return false
    }

    private func sample(in window: UIWindow) -> Sample? {
        guard let primary else { return nil }
        return Sample(first: primary.location(in: window), second: secondary?.location(in: window))
    }

    private func rebaseSample(in window: UIWindow) {
        sampleWindow = window
        previous = sample(in: window)
    }

    private func deliverMovement() {
        guard let selection = view as? SelectionView, let window = selection.window,
              let current = sample(in: window) else { return }
        let before = previous
        let sameWindow = sampleWindow === window
        // Consume every window-space sample, including updates the model clamps.
        sampleWindow = window
        previous = current
        guard sameWindow, let before, before != current, (before.second == nil) == (current.second == nil) else { return }
        state = .changed

        if let oldSecond = before.second, let newSecond = current.second {
            let old = CGPoint(x: oldSecond.x - before.first.x, y: oldSecond.y - before.first.y)
            let new = CGPoint(x: newSecond.x - current.first.x, y: newSecond.y - current.first.y)
            let oldLength = hypot(old.x, old.y), newLength = hypot(new.x, new.y)
            let center = selection.convert(selection.selectionCenter, to: window)
            let previousCentroid = CGPoint(x: before.first.x + old.x / 2 - center.x, y: before.first.y + old.y / 2 - center.y)
            let currentCentroid = CGPoint(x: current.first.x + new.x / 2 - center.x, y: current.first.y + new.y / 2 - center.y)
            let stableSpan = oldLength > 2 && newLength > 2
            let scale = stableSpan ? newLength / oldLength : 1
            let angle = stableSpan ? Double(atan2(old.x * new.y - old.y * new.x, old.x * new.x + old.y * new.y)) : 0
            selection.onTransform(previousCentroid, currentCentroid, scale, angle)
            return
        }

        let delta = CGSize(width: current.first.x - before.first.x, height: current.first.y - before.first.y)
        if let handle {
            if handle.isEdge {
                selection.onResizeEdge?(handle, delta)
            } else {
                let center = selection.convert(selection.selectionCenter, to: window)
                if handle == .rotation {
                    let angle = TransformSelectionGeometry.rotationDelta(from: before.first, to: current.first, center: center)
                    if angle != 0 { selection.onRotate(angle) }
                } else {
                    let corner = selection.convert(selection.center(of: handle), to: window)
                    let factor = TransformSelectionGeometry.scaleDelta(from: before.first, to: current.first, center: center, corner: corner)
                    if factor != 1 { selection.onScale(factor) }
                }
            }
        } else {
            selection.onMove(delta)
        }
    }
}

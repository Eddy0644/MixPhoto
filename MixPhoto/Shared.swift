import SwiftUI
import ImageIO

struct MixError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct CollageTemplate: Codable, Identifiable, Hashable {
    var version: Int = 1
    var id: String
    var name: String
    var aspect: [Double]
    var cells: [[Double]]
    var shapes: [MaskShape]?
    var allowsOverlap: Bool?
    var layoutAxis: String?
    var bands: [Int]?
    var ratio: Double { aspect[0] / aspect[1] }
}

enum MaskKind: String, Codable, CaseIterable {
    case rectangle, rounded, ellipse, polygon
}

struct MaskShape: Codable, Hashable {
    var kind: MaskKind = .rectangle
    var points: [[Double]]?
    static let rectangle = MaskShape()
    static let rounded = MaskShape(kind: .rounded)
    static let ellipse = MaskShape(kind: .ellipse)

    static let presets: [(name: String, shape: MaskShape)] = [
        ("矩形", .rectangle), ("圆角", .rounded), ("椭圆", .ellipse),
        ("三角形", MaskShape(kind: .polygon, points: [[0.5, 0], [1, 1], [0, 1]])),
        ("菱形", MaskShape(kind: .polygon, points: [[0.5, 0], [1, 0.5], [0.5, 1], [0, 0.5]])),
        ("五边形", MaskShape(kind: .polygon, points: [[0.5, 0], [1, 0.38], [0.81, 1], [0.19, 1], [0, 0.38]])),
        ("六边形", MaskShape(kind: .polygon, points: [[0.25, 0], [0.75, 0], [1, 0.5], [0.75, 1], [0.25, 1], [0, 0.5]])),
        ("星形", MaskShape(kind: .polygon, points: [[0.5, 0], [0.62, 0.35], [0.98, 0.35], [0.69, 0.57],
                                                       [0.8, 0.94], [0.5, 0.71], [0.2, 0.94], [0.31, 0.57],
                                                       [0.02, 0.35], [0.38, 0.35]]))
    ]
}

struct PhotoInput: Identifiable {
    let id: UUID
    let url: URL
    let assetIdentifier: String?
    let pixelSize: CGSize
    let thumbnail: UIImage
    let captureDate: String?
    let gps: [String: Any]?
}

struct PhotoTransform: Codable, Equatable {
    var angle: Double = 0 // radians, clockwise in UIKit coordinates
    var zoom: Double = 1 // relative to fit; never recomputed when rotating
    var offset: CGSize = .zero // canvas-axis displacement normalized by mask width/height
    var fit: PhotoFit = .contain
}

enum PhotoFit: String, CaseIterable, Codable { case contain, cover }

struct CollageCell: Identifiable {
    var id = UUID()
    var rect: CGRect // normalized canvas coordinates; may extend beyond the canvas
    var shape: MaskShape = .rectangle
    var photo: PhotoInput?
    var transform = PhotoTransform()
    var angle: Double = 0 // radians; rotates the mask and its contents around the frame center
    var border = MaskBorder()
}

struct MaskBorder: Codable, Equatable {
    var width: CGFloat = 0 // native canvas pixels, inside the mask
    var color = CanvasColor()
}

struct CollageImageLayer: Identifiable {
    var id = UUID()
    var photo: PhotoInput
    var center = CGPoint(x: 0.5, y: 0.5) // normalized canvas coordinates
    var size: CGSize // native canvas pixels
    var angle: Double = 0 // radians
}

struct CanvasColor: Codable, Equatable {
    var red: Double = 1
    var green: Double = 1
    var blue: Double = 1
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
    var color: Color { Color(uiColor: uiColor) }
    init(red: Double = 1, green: Double = 1, blue: Double = 1) {
        self.red = red; self.green = green; self.blue = blue
    }
    init(color: Color) {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        red = r; green = g; blue = b
    }
}

struct CanvasBackground {
    var color = CanvasColor()
    var photo: PhotoInput?
    var transform = PhotoTransform(fit: .cover)
}

struct CollageDraft {
    var id = UUID()
    var title: String
    var canvasSize: CGSize
    var cells: [CollageCell]
    var photos: [PhotoInput]
    var targetCount: Int
    var gap: CGFloat = 0 // native canvas pixels
    var background = CanvasBackground()
    var textLayers: [CollageTextLayer] = []
    var imageLayers: [CollageImageLayer] = []
    var layerOrder: [UUID] = [] // bottom to top; the background is always below these layers
    var ratio: Double { canvasSize.width / canvasSize.height }

    var orderedLayerIDs: [UUID] {
        var remaining = Set<UUID>()
        remaining.reserveCapacity(cells.count + imageLayers.count + textLayers.count)
        for cell in cells { remaining.insert(cell.id) }
        for image in imageLayers { remaining.insert(image.id) }
        for text in textLayers { remaining.insert(text.id) }
        var result: [UUID] = []
        result.reserveCapacity(remaining.count)
        func append(_ id: UUID) {
            if remaining.remove(id) != nil { result.append(id) }
        }
        for id in layerOrder { append(id) }
        for cell in cells { append(cell.id) }
        for image in imageLayers { append(image.id) }
        for text in textLayers { append(text.id) }
        return result
    }

    var metadataPhotos: [PhotoInput] { distinctPhotos(includingImports: true) }
    var usedPhotos: [PhotoInput] { distinctPhotos(includingImports: false) }

    private func distinctPhotos(includingImports: Bool) -> [PhotoInput] {
        var seen = Set<UUID>()
        var result: [PhotoInput] = []
        func append(_ photo: PhotoInput?) {
            if let photo, seen.insert(photo.id).inserted { result.append(photo) }
        }
        if includingImports {
            for photo in photos { append(photo) }
            append(background.photo)
        }
        for cell in cells { append(cell.photo) }
        if !includingImports { append(background.photo) }
        for image in imageLayers { append(image.photo) }
        return result
    }
}

struct MetadataChoice {
    var dateSourceID: UUID?
    var gpsSourceID: UUID?
}

struct ExportCandidate: Identifiable {
    let id: Int
    let name: String
    let url: URL
    let bytes: Int64
}

struct ExportResult {
    let candidates: [ExportCandidate]
    let pixelSize: CGSize
    let downscaled: Bool
    let directory: URL
}

enum Preferences {
    static let askDelete = "askDelete"
    static let askMetadata = "askMetadata"
    static let autoSaveDraft = "autoSaveDraft"
}

enum CollageTextStyle: String, CaseIterable, Codable, Identifiable {
    case standard = "默认", rounded = "圆体", serif = "衬线", monospaced = "等宽"
    var id: String { rawValue }

    var design: UIFontDescriptor.SystemDesign {
        switch self {
        case .standard: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

struct CollageTextLayer: Identifiable, Codable, Equatable {
    var id = UUID()
    var text = ""
    var center = CGPoint(x: 0.5, y: 0.5) // normalized canvas coordinates
    var fontSize: CGFloat = 72 // native canvas pixels, independent of Dynamic Type
    var style: CollageTextStyle = .standard
    var isBold = false
    var color = CanvasColor(red: 0, green: 0, blue: 0)
    var angle: Double = 0 // radians
    var scale: CGFloat = 1 // relative to the intrinsic native text size
    var wrapWidth: CGFloat? = nil // native pixels; pinned before the first canvas-width change

    mutating func move(from origin: CGPoint, translation: CGSize, displayedCanvas: CGSize) {
        guard displayedCanvas.width > 0, displayedCanvas.height > 0 else { return }
        // Keep the center on the canvas; an edge may extend outside, but text cannot disappear.
        center = CGPoint(x: min(1, max(0, origin.x + translation.width / displayedCanvas.width)),
                         y: min(1, max(0, origin.y + translation.height / displayedCanvas.height)))
    }
}

/// UIKit text layout is shared by the canvas and the JPEG renderer, including wrapping.
enum CollageTextRenderer {
    struct Layout {
        let text: NSAttributedString
        let size: CGSize

        func draw(context: CGContext) {
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            text.draw(with: CGRect(origin: .zero, size: size),
                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }

    private static func attributedText(_ layer: CollageTextLayer) -> NSAttributedString {
        let base = UIFont.systemFont(ofSize: layer.fontSize, weight: layer.isBold ? .bold : .regular)
        let font = base.fontDescriptor.withDesign(layer.style.design)
            .map { UIFont(descriptor: $0, size: layer.fontSize) } ?? base
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: layer.text, attributes: [
            .font: font, .foregroundColor: layer.color.uiColor, .paragraphStyle: paragraph
        ])
    }

    static func wrappingWidth(of layer: CollageTextLayer, canvasSize: CGSize) -> CGFloat {
        max(1, layer.wrapWidth ?? canvasSize.width * 0.9)
    }

    static func layout(of layer: CollageTextLayer, canvasSize: CGSize) -> Layout {
        let text = attributedText(layer)
        let bounds = text.boundingRect(
            with: CGSize(width: wrappingWidth(of: layer, canvasSize: canvasSize), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return Layout(text: text, size: CGSize(width: max(1, ceil(bounds.width)), height: max(1, ceil(bounds.height))))
    }

    static func size(of layer: CollageTextLayer, canvasSize: CGSize) -> CGSize {
        layout(of: layer, canvasSize: canvasSize).size
    }

    /// Unrotated frame at the user-selected scale, in native canvas pixels.
    static func frame(of layer: CollageTextLayer, canvasSize: CGSize) -> CGRect {
        let intrinsic = size(of: layer, canvasSize: canvasSize)
        let width = intrinsic.width * layer.scale, height = intrinsic.height * layer.scale
        return CGRect(x: layer.center.x * canvasSize.width - width / 2,
                      y: layer.center.y * canvasSize.height - height / 2,
                      width: width, height: height)
    }

    /// The context must have a top-left origin and use native canvas units.
    static func draw(_ layer: CollageTextLayer, canvasSize: CGSize, context: CGContext) {
        guard !layer.text.isEmpty else { return }
        let layout = layout(of: layer, canvasSize: canvasSize)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: layer.center.x * canvasSize.width, y: layer.center.y * canvasSize.height)
        context.rotate(by: layer.angle)
        context.scaleBy(x: layer.scale, y: layer.scale)
        context.translateBy(x: -layout.size.width / 2, y: -layout.size.height / 2)
        layout.draw(context: context)
    }
}

/// Drawing only. The caller sizes, rotates and positions the unrotated glyph view.
struct CollageTextGlyphs: UIViewRepresentable {
    var layer: CollageTextLayer
    var canvasSize: CGSize

    func makeUIView(context: Context) -> GlyphView {
        let view = GlyphView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.contentMode = .redraw
        return view
    }

    func updateUIView(_ uiView: GlyphView, context: Context) {
        uiView.update(layer: layer, canvasSize: canvasSize)
    }

    final class GlyphView: UIView {
        private var layerContent = CollageTextLayer()
        private var wrapWidth: CGFloat = 0
        private var layout: CollageTextRenderer.Layout?

        func update(layer: CollageTextLayer, canvasSize: CGSize) {
            let width = CollageTextRenderer.wrappingWidth(of: layer, canvasSize: canvasSize)
            guard layer.text != layerContent.text || layer.fontSize != layerContent.fontSize
                    || layer.style != layerContent.style || layer.isBold != layerContent.isBold
                    || layer.color != layerContent.color || width != wrapWidth else { return }
            layerContent = layer
            wrapWidth = width
            layout = layer.text.isEmpty ? nil : CollageTextRenderer.layout(of: layer, canvasSize: canvasSize)
            setNeedsDisplay()
        }

        override func draw(_ rect: CGRect) {
            guard let context = UIGraphicsGetCurrentContext(), let layout else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: bounds.width / layout.size.width, y: bounds.height / layout.size.height)
            layout.draw(context: context)
        }
    }
}

/// Edit a value copy; cancellation leaves the draft untouched. The caller inserts or replaces by ID.
struct CollageTextComposer: View {
    @Environment(\.dismiss) private var dismiss
    @State private var layer: CollageTextLayer
    private let sizeRange: ClosedRange<CGFloat>
    private let onSave: (CollageTextLayer) -> Void
    private let onDelete: (UUID) -> Void

    init(layer: CollageTextLayer, canvasSize: CGSize, onSave: @escaping (CollageTextLayer) -> Void,
         onDelete: @escaping (UUID) -> Void) {
        _layer = State(initialValue: layer)
        self.onSave = onSave
        self.onDelete = onDelete
        // Resizing the canvas never changes an existing text layer's native font size.
        let lower = min(layer.fontSize, max(1, canvasSize.width * 0.01))
        let upper = max(layer.fontSize, max(2, canvasSize.width * 0.35))
        sizeRange = lower...upper
    }

    private var previewDesign: Font.Design {
        switch layer.style {
        case .standard: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("文字内容").font(.headline)
                    CollageTextInput(text: $layer.text)
                        .frame(height: 128)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25))
                            .allowsHitTesting(false))

                    Divider()
                    Text("样式").font(.headline)
                    HStack {
                        Text("字体")
                        Spacer()
                        Picker("字体", selection: $layer.style) {
                            ForEach(CollageTextStyle.allCases) { style in Text(style.rawValue).tag(style) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("textFontPicker")
                    }
                    Toggle("粗体", isOn: $layer.isBold)
                        .accessibilityIdentifier("textBoldToggle")
                    ColorPicker("颜色", selection: Binding(get: { layer.color.color }, set: {
                        layer.color = CanvasColor(color: $0)
                    }), supportsOpacity: false)
                    .accessibilityIdentifier("textColorPicker")
                    VStack(alignment: .leading) {
                        Text("字号：\(Double(layer.fontSize), specifier: "%.0f") 像素")
                        Slider(value: $layer.fontSize, in: sizeRange)
                            .accessibilityLabel("文字字号")
                            .accessibilityIdentifier("textSizeSlider")
                    }

                    Divider()
                    Text("样式预览").font(.headline)
                    // Sample only the typography; native canvas sizes belong to the canvas renderer.
                    Text(String(layer.text.prefix(120)))
                        .font(.system(size: 22, weight: layer.isBold ? .bold : .regular, design: previewDesign))
                        .foregroundColor(layer.color.color)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity)
                        .frame(height: 104)
                        .background(Color.white)
                        .clipped()
                        .accessibilityHidden(true)

                    Button(role: .destructive) {
                        onDelete(layer.id)
                        dismiss()
                    } label: { Label("删除文字", systemImage: "trash") }
                    .accessibilityIdentifier("textDeleteButton")
                }
                .padding()
            }
            .navigationTitle("编辑文字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("textCancelButton")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onSave(layer)
                        dismiss()
                    }
                    .disabled(layer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("textSaveButton")
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// Fixed-height, scrolling input; setting a new font or preview size never relays out the editor.
private struct CollageTextInput: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        view.isScrollEnabled = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = "文字内容"
        view.accessibilityIdentifier = "textContent"
        view.text = text
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        // Never replace marked input, or reset the caret on our own binding update.
        if view.markedTextRange == nil, view.text != text { view.text = text }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ textView: UITextView) {
            let value = textView.text ?? ""
            if text.wrappedValue != value { text.wrappedValue = value }
        }
    }
}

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

struct PhotoTransform: Equatable {
    var angle: Double = 0 // radians, clockwise in UIKit coordinates
    var zoom: Double = 1 // relative to fit; never recomputed when rotating
    var offset: CGSize = .zero // canvas-axis displacement normalized by mask width/height
    var fit: PhotoFit = .contain
}

enum PhotoFit: String, CaseIterable { case contain, cover }

struct CollageCell: Identifiable {
    var id = UUID()
    var rect: CGRect // normalized canvas coordinates; may extend beyond the canvas
    var shape: MaskShape = .rectangle
    var photo: PhotoInput?
    var transform = PhotoTransform()
}

struct CanvasColor: Equatable {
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
    var title: String
    var canvasSize: CGSize
    var cells: [CollageCell]
    var photos: [PhotoInput]
    var targetCount: Int
    var gap: CGFloat = 0 // native canvas pixels
    var background = CanvasBackground()
    var textLayers: [CollageTextLayer] = [] // back to front, above all photos
    var ratio: Double { canvasSize.width / canvasSize.height }
    var metadataPhotos: [PhotoInput] {
        var result = photos
        if let photo = background.photo, !result.contains(where: { $0.id == photo.id }) { result.append(photo) }
        return result
    }
    var usedPhotos: [PhotoInput] {
        var seen = Set<UUID>()
        return (cells.compactMap(\.photo) + [background.photo].compactMap { $0 }).filter { seen.insert($0.id).inserted }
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
}

enum CollageTextStyle: String, CaseIterable, Identifiable {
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

struct CollageTextLayer: Identifiable, Equatable {
    var id = UUID()
    var text = ""
    var center = CGPoint(x: 0.5, y: 0.5) // normalized canvas coordinates
    var fontSize: CGFloat = 72 // native canvas pixels, independent of Dynamic Type
    var style: CollageTextStyle = .standard
    var isBold = false
    var color = CanvasColor(red: 0, green: 0, blue: 0)

    mutating func move(from origin: CGPoint, translation: CGSize, displayedCanvas: CGSize) {
        guard displayedCanvas.width > 0, displayedCanvas.height > 0 else { return }
        // Keep the center on the canvas; an edge may extend outside, but text cannot disappear.
        center = CGPoint(x: min(1, max(0, origin.x + translation.width / displayedCanvas.width)),
                         y: min(1, max(0, origin.y + translation.height / displayedCanvas.height)))
    }
}

/// UIKit text layout is shared by the live overlay and the JPEG renderer, including wrapping.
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

    static func layout(of layer: CollageTextLayer, canvasSize: CGSize) -> Layout {
        let text = attributedText(layer)
        let bounds = text.boundingRect(
            with: CGSize(width: max(1, canvasSize.width * 0.9), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return Layout(text: text, size: CGSize(width: max(1, ceil(bounds.width)), height: max(1, ceil(bounds.height))))
    }

    static func size(of layer: CollageTextLayer, canvasSize: CGSize) -> CGSize {
        layout(of: layer, canvasSize: canvasSize).size
    }

    static func frame(of layer: CollageTextLayer, canvasSize: CGSize) -> CGRect {
        let size = size(of: layer, canvasSize: canvasSize)
        return CGRect(x: layer.center.x * canvasSize.width - size.width / 2,
                      y: layer.center.y * canvasSize.height - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// The context must have a top-left origin, like the editor and UIKit drawing contexts.
    static func draw(_ layers: [CollageTextLayer], canvasSize: CGSize, outputSize: CGSize,
                     context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(origin: .zero, size: outputSize))
        context.scaleBy(x: outputSize.width / canvasSize.width, y: outputSize.height / canvasSize.height)
        for layer in layers {
            context.saveGState()
            let layout = layout(of: layer, canvasSize: canvasSize)
            context.translateBy(x: layer.center.x * canvasSize.width - layout.size.width / 2,
                                y: layer.center.y * canvasSize.height - layout.size.height / 2)
            layout.draw(context: context)
            context.restoreGState()
        }
    }
}

private struct CollageTextGlyphs: UIViewRepresentable {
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
        uiView.textLayer = layer
        uiView.canvasSize = canvasSize
        uiView.setNeedsDisplay()
    }

    final class GlyphView: UIView {
        var textLayer = CollageTextLayer()
        var canvasSize = CGSize(width: 1, height: 1)

        override func draw(_ rect: CGRect) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            let layout = CollageTextRenderer.layout(of: textLayer, canvasSize: canvasSize)
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: bounds.width / layout.size.width, y: bounds.height / layout.size.height)
            layout.draw(context: context)
        }
    }
}

/// Place exactly over the displayed canvas. Only each text's bounds accept taps and drags.
struct CollageTextOverlay: View {
    @Binding var layers: [CollageTextLayer]
    var canvasSize: CGSize
    var onEdit: (CollageTextLayer) -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach($layers) { $layer in
                    CollageTextItem(layer: $layer, canvasSize: canvasSize,
                                    displayedCanvas: proxy.size, onEdit: onEdit)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
    }
}

private struct CollageTextItem: View {
    @Binding var layer: CollageTextLayer
    var canvasSize: CGSize
    var displayedCanvas: CGSize
    var onEdit: (CollageTextLayer) -> Void
    @State private var dragOrigin: CGPoint?

    var body: some View {
        let nativeFrame = CollageTextRenderer.frame(of: layer, canvasSize: canvasSize)
        let scaleX = displayedCanvas.width / canvasSize.width
        let scaleY = displayedCanvas.height / canvasSize.height
        CollageTextGlyphs(layer: layer, canvasSize: canvasSize)
            .frame(width: nativeFrame.width * scaleX, height: nativeFrame.height * scaleY)
            .contentShape(Rectangle())
            .onTapGesture { onEdit(layer) }
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { value in
                    if dragOrigin == nil { dragOrigin = layer.center }
                    layer.move(from: dragOrigin ?? layer.center, translation: value.translation,
                               displayedCanvas: displayedCanvas)
                }
                .onEnded { _ in dragOrigin = nil })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("文字：\(layer.text)")
            .accessibilityHint("轻点编辑，拖动移动")
            .accessibilityIdentifier("textLayer-\(layer.id.uuidString)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onEdit(layer) }
            .position(x: layer.center.x * displayedCanvas.width, y: layer.center.y * displayedCanvas.height)
    }
}

/// Edit a value copy; cancellation leaves the draft untouched. The caller inserts or replaces by ID.
struct CollageTextComposer: View {
    @Environment(\.dismiss) private var dismiss
    @State var layer: CollageTextLayer
    var canvasSize: CGSize
    var onSave: (CollageTextLayer) -> Void
    var onDelete: (UUID) -> Void

    private var sizeRange: ClosedRange<CGFloat> {
        max(1, canvasSize.width * 0.01)...max(2, canvasSize.width * 0.35)
    }

    var body: some View {
        NavigationView {
            Form {
                Section("文字内容") {
                    TextEditor(text: $layer.text)
                        .frame(minHeight: 120)
                        .accessibilityLabel("文字内容")
                        .accessibilityIdentifier("textContent")
                }
                Section("样式") {
                    Picker("字体", selection: $layer.style) {
                        ForEach(CollageTextStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .accessibilityIdentifier("textFontPicker")
                    Toggle("粗体", isOn: $layer.isBold)
                        .accessibilityIdentifier("textBoldToggle")
                    ColorPicker("颜色", selection: Binding(get: { layer.color.color }, set: {
                        layer.color = CanvasColor(color: $0)
                    }), supportsOpacity: false)
                    .accessibilityIdentifier("textColorPicker")
                    VStack(alignment: .leading) {
                        Text("字号：\(Int(layer.fontSize.rounded())) 像素")
                        Slider(value: $layer.fontSize, in: sizeRange)
                            .accessibilityLabel("文字字号")
                            .accessibilityIdentifier("textSizeSlider")
                    }
                }
                Section("效果预览") {
                    GeometryReader { proxy in
                        let size = CollageTextRenderer.size(of: layer, canvasSize: canvasSize)
                        let scale = min(proxy.size.width / max(1, size.width),
                                        proxy.size.height / max(1, size.height), 1)
                        CollageTextGlyphs(layer: layer, canvasSize: canvasSize)
                            .frame(width: size.width * scale, height: size.height * scale)
                            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                    }
                    .frame(height: 140)
                    .background(Color.white)
                    .clipped()
                }
                Section {
                    Button(role: .destructive) {
                        onDelete(layer.id)
                        dismiss()
                    } label: { Label("删除文字", systemImage: "trash") }
                    .accessibilityIdentifier("textDeleteButton")
                }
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

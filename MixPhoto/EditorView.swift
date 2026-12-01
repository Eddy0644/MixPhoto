import SwiftUI

struct EditorView: View {
    @State private var draft: CollageDraft
    @StateObject private var sourceLifetime: EditorSourceLifetime
    @State private var selectedIndex = 0
    @State private var aspectRatio: EditorAspectRatio
    @State private var swapping = false
    @State private var swapFirstIndex: Int?
    @State private var gestureSession: EditorGestureSession?

    init(draft: CollageDraft) {
        _draft = State(initialValue: draft)
        _sourceLifetime = StateObject(wrappedValue: EditorSourceLifetime(photos: draft.placements.map(\.photo)))
        _aspectRatio = State(initialValue: EditorAspectRatio.allCases.first {
            abs($0.value(templateRatio: draft.template.ratio) - draft.ratio) < 0.000001
        } ?? .template)
    }

    var body: some View {
        GeometryReader { proxy in
            let sideBySide = proxy.size.width >= 700 && proxy.size.width > proxy.size.height
            if sideBySide {
                HStack(alignment: .top, spacing: 20) {
                    canvasPanel(available: CGSize(width: max(1, proxy.size.width - 352), height: max(1, proxy.size.height - 104)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    ScrollView {
                        controls
                            .padding(.vertical, 16)
                    }
                    .frame(width: 300)
                }
                .padding(.horizontal, 16)
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        canvasPanel(available: CGSize(width: max(1, min(760, proxy.size.width - 32)), height: max(180, min(600, proxy.size.height * 0.58))))
                        controls
                    }
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(16)
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("编辑拼图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ExportView(draft: clampedDraft)
                } label: {
                    Label("预览导出", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("export-preview")
            }
        }
        .onChange(of: aspectRatio) { _, newValue in
            gestureSession = nil
            draft.ratio = newValue.value(templateRatio: draft.template.ratio)
            clampAllPlacements()
        }
    }

    private func canvasPanel(available: CGSize) -> some View {
        let width = min(available.width, available.height * draft.ratio)
        let size = CGSize(width: width, height: width / draft.ratio)
        return VStack(spacing: 10) {
            Text("\(draft.template.name) · \(sourceLifetime.photoCount) 张照片")
                .font(.subheadline.weight(.medium))
                .accessibilityIdentifier("editor-template")
            ZStack(alignment: .topLeading) {
                Color.white
                ForEach(draft.template.cells.indices, id: \.self) { index in
                    let cell = draft.template.cells[index]
                    let cellSize = CGSize(width: cell[2] * size.width, height: cell[3] * size.height)
                    photoCell(index: index, size: cellSize)
                        .position(x: (cell[0] + cell[2] / 2) * size.width,
                                  y: (cell[1] + cell[3] / 2) * size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            .accessibilityIdentifier("editor-canvas")
            Text(swapping ? swapInstruction : "轻点选择 · 拖动平移 · 双指缩放和旋转")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("editor-instructions")
        }
        .frame(maxWidth: .infinity)
    }

    private func photoCell(index: Int, size: CGSize) -> some View {
        let placement = draft.placements[index]
        let geometry = CollageGeometry.placement(source: placement.photo.pixelSize, cell: size, transform: placement.transform)
        let highlighted = swapping ? swapFirstIndex == index : selectedIndex == index
        return ZStack {
            Image(uiImage: placement.photo.thumbnail)
                .resizable()
                .frame(width: geometry.imageSize.width, height: geometry.imageSize.height)
                .rotationEffect(.radians(geometry.angle))
                .offset(geometry.offset)
                .accessibilityHidden(true)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .overlay {
            if highlighted {
                Rectangle()
                    .strokeBorder(swapping ? Color.orange : Color.accentColor, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .onTapGesture { selectCell(index) }
        .simultaneousGesture(editGesture(index: index, cellSize: size))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(index + 1) 格照片")
        .accessibilityValue(highlighted ? "已选择" : "未选择")
        .accessibilityHint(swapping ? "轻点选择要交换的照片" : "轻点选择后，可用下方滑块精确调整")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { selectCell(index) }
        .accessibilityIdentifier("cell-\(index)")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("画幅")
                    .font(.headline)
                Spacer()
                Picker("画幅", selection: $aspectRatio) {
                    ForEach(EditorAspectRatio.allCases) { ratio in
                        Text(ratio.title).tag(ratio)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("aspect-ratio")
            }

            HStack {
                Text("第 \(selectedIndex + 1) 格")
                    .font(.headline)
                Spacer()
                Button {
                    finishGesture()
                    swapping.toggle()
                    swapFirstIndex = nil
                } label: {
                    Label(swapping ? "取消交换" : "交换照片", systemImage: "arrow.left.arrow.right")
                }
                .accessibilityIdentifier("swap")
                .accessibilityValue(swapping ? "正在选择交换照片" : "未开启")
            }

            VStack(alignment: .leading, spacing: 16) {
                precisionSlider(title: "缩放", value: zoomBinding, range: 1...8,
                                display: String(format: "%.2f×", selectedTransform.zoom), identifier: "zoom-slider")
                precisionSlider(title: "旋转", value: angleBinding, range: -180...180,
                                display: String(format: "%.1f°", selectedTransform.angle * 180 / .pi), identifier: "rotation-slider")
                offsetSlider(horizontal: true)
                offsetSlider(horizontal: false)
                HStack {
                    Spacer()
                    Button {
                        gestureSession = nil
                        draft.placements[selectedIndex].transform = PhotoTransform()
                    } label: {
                        Label("复位当前照片", systemImage: "arrow.counterclockwise")
                    }
                    .accessibilityIdentifier("reset")
                }
            }
            .disabled(swapping)

            Text("缩放以当前旋转角度的最小覆盖为 1×。平移滑块沿照片自身方向移动，边缘始终填满；交换会保留各照片的调整并适配新格子。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func precisionSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>, display: String, identifier: String) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(display)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Slider(value: value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(display)
                .accessibilityIdentifier(identifier)
        }
    }

    private func offsetSlider(horizontal: Bool) -> some View {
        let limits = offsetLimits(index: selectedIndex)
        let limit = horizontal ? limits.width : limits.height
        let current = horizontal ? selectedTransform.offset.width : selectedTransform.offset.height
        let binding = Binding<Double>(get: {
            let offset = draft.placements[selectedIndex].transform.offset
            return Double(horizontal ? offset.width : offset.height)
        }, set: { value in
            updateSelected { transform in
                if horizontal {
                    transform.offset.width = CGFloat(value)
                } else {
                    transform.offset.height = CGFloat(value)
                }
            }
        })
        return precisionSlider(title: horizontal ? "水平平移（照片方向）" : "垂直平移（照片方向）",
                               value: binding, range: limit > 0.000001 ? -Double(limit)...Double(limit) : -1...1,
                               display: String(format: "%+.1f%%", Double(current) * 100),
                               identifier: horizontal ? "horizontal-offset-slider" : "vertical-offset-slider")
            .disabled(limit <= 0.000001)
    }

    private var selectedTransform: PhotoTransform { draft.placements[selectedIndex].transform }

    private var zoomBinding: Binding<Double> {
        Binding(get: { selectedTransform.zoom }, set: { value in
            updateSelected { $0.zoom = value }
        })
    }

    private var angleBinding: Binding<Double> {
        Binding(get: { selectedTransform.angle * 180 / .pi }, set: { value in
            updateSelected { $0.angle = value * .pi / 180 }
        })
    }

    private var swapInstruction: String {
        if let first = swapFirstIndex {
            return "已选第 \(first + 1) 格，请轻点另一格；再次轻点可取消选择"
        }
        return "请依次轻点要交换的两格照片"
    }

    private func selectCell(_ index: Int) {
        finishGesture()
        if swapping {
            if let first = swapFirstIndex {
                guard first != index else {
                    swapFirstIndex = nil
                    return
                }
                draft.placements.swapAt(first, index)
                clampPlacement(index: first)
                clampPlacement(index: index)
                selectedIndex = index
                swapFirstIndex = nil
                swapping = false
            } else {
                swapFirstIndex = index
            }
        } else {
            selectedIndex = index
        }
    }

    private func editGesture(index: Int, cellSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .simultaneously(with: MagnifyGesture())
            .simultaneously(with: RotateGesture())
            .onChanged { value in
                guard !swapping else { return }
                if gestureSession?.index != index {
                    finishGesture()
                    selectedIndex = index
                    gestureSession = EditorGestureSession(index: index, initial: draft.placements[index].transform)
                }
                guard var session = gestureSession else { return }
                if let drag = value.first?.first { session.translation = drag.translation }
                if let magnification = value.first?.second { session.magnification = Double(magnification.magnification) }
                if let rotation = value.second { session.rotation = rotation.rotation.radians }
                gestureSession = session

                var transform = session.initial
                transform.zoom = min(8, max(1, session.initial.zoom * session.magnification))
                transform.angle = normalizedAngle(session.initial.angle + session.rotation)
                let cosine = cos(transform.angle)
                let sine = sin(transform.angle)
                let dx = session.translation.width
                let dy = session.translation.height
                // Geometry stores image-axis offsets, while a drag is in canvas axes.
                transform.offset.width += (cosine * dx + sine * dy) / cellSize.width
                transform.offset.height += (-sine * dx + cosine * dy) / cellSize.height
                draft.placements[index].transform = transform
            }
            .onEnded { _ in finishGesture() }
    }

    private func finishGesture() {
        guard let session = gestureSession else { return }
        clampPlacement(index: session.index)
        gestureSession = nil
    }

    private func updateSelected(_ update: (inout PhotoTransform) -> Void) {
        finishGesture()
        update(&draft.placements[selectedIndex].transform)
        clampPlacement(index: selectedIndex)
    }

    private func logicalCellSize(index: Int) -> CGSize {
        let cell = draft.template.cells[index]
        return CGSize(width: cell[2] * draft.ratio, height: cell[3])
    }

    private func offsetLimits(index: Int) -> CGSize {
        let placement = draft.placements[index]
        let cell = logicalCellSize(index: index)
        let geometry = CollageGeometry.placement(source: placement.photo.pixelSize, cell: cell, transform: placement.transform)
        let cosine = abs(cos(geometry.angle))
        let sine = abs(sin(geometry.angle))
        let extentX = (cosine * cell.width + sine * cell.height) / 2
        let extentY = (sine * cell.width + cosine * cell.height) / 2
        return CGSize(width: max(0, geometry.imageSize.width / 2 - extentX) / cell.width,
                      height: max(0, geometry.imageSize.height / 2 - extentY) / cell.height)
    }

    private func clampPlacement(index: Int) {
        draft.placements[index].transform = clampedTransform(index: index)
    }

    private func clampedTransform(index: Int) -> PhotoTransform {
        let placement = draft.placements[index]
        let cell = logicalCellSize(index: index)
        var transform = placement.transform
        transform.angle = normalizedAngle(transform.angle)
        transform.zoom = min(8, max(1, transform.zoom))
        let geometry = CollageGeometry.placement(source: placement.photo.pixelSize, cell: cell, transform: transform)
        let cosine = cos(geometry.angle)
        let sine = sin(geometry.angle)
        // Convert the actual clamped canvas displacement back to stored image axes.
        transform.offset = CGSize(width: (cosine * geometry.offset.width + sine * geometry.offset.height) / cell.width,
                                  height: (-sine * geometry.offset.width + cosine * geometry.offset.height) / cell.height)
        return transform
    }

    private func clampAllPlacements() {
        for index in draft.placements.indices { clampPlacement(index: index) }
    }

    private var clampedDraft: CollageDraft {
        var result = draft
        for index in result.placements.indices {
            result.placements[index].transform = clampedTransform(index: index)
        }
        return result
    }

    private func normalizedAngle(_ angle: Double) -> Double {
        let wrapped = (angle + .pi).truncatingRemainder(dividingBy: 2 * .pi)
        return (wrapped < 0 ? wrapped + 2 * .pi : wrapped) - .pi
    }
}

private struct EditorGestureSession {
    let index: Int
    let initial: PhotoTransform
    var translation: CGSize = .zero
    var magnification: Double = 1
    var rotation: Double = 0
}

private enum EditorAspectRatio: String, CaseIterable, Identifiable {
    case template, square, fourThree, threeFour, threeTwo, twoThree, sixteenNine, nineSixteen

    var id: Self { self }

    var title: String {
        switch self {
        case .template: return "模板默认"
        case .square: return "1:1"
        case .fourThree: return "4:3"
        case .threeFour: return "3:4"
        case .threeTwo: return "3:2"
        case .twoThree: return "2:3"
        case .sixteenNine: return "16:9"
        case .nineSixteen: return "9:16"
        }
    }

    func value(templateRatio: Double) -> Double {
        switch self {
        case .template: return templateRatio
        case .square: return 1
        case .fourThree: return 4.0 / 3.0
        case .threeFour: return 3.0 / 4.0
        case .threeTwo: return 3.0 / 2.0
        case .twoThree: return 2.0 / 3.0
        case .sixteenNine: return 16.0 / 9.0
        case .nineSixteen: return 9.0 / 16.0
        }
    }
}

// The navigation stack keeps this owner alive while ExportView is pushed. Unlike
// onDisappear, deinit only releases source files when the editing session is gone.
private final class EditorSourceLifetime: ObservableObject {
    private let urls: Set<URL>
    let photoCount: Int

    init(photos: [PhotoInput]) {
        urls = Set(photos.map(\.url))
        photoCount = photos.count
    }

    deinit {
        for url in urls where url.isFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

import SwiftUI
import PhotosUI

struct EditorView: View {
    @State private var draft: CollageDraft
    @StateObject private var sourceLifetime: EditorSourceLifetime
    @StateObject private var selectionLoader = PhotoSelectionLoader()
    @State private var selectedID: UUID?
    @State private var mode = EditorMode.photo
    @State private var backgroundEditing = false
    @State private var aspectRatio = EditorAspectRatio.original
    @State private var swapping = false
    @State private var swapFirstID: UUID?
    @State private var resizingID: UUID?
    @State private var sourceTarget: EditorPhotoTarget?
    @State private var pickerTarget: EditorPhotoTarget?
    @State private var requestedPicker: EditorPhotoTarget?
    @State private var pendingSelection: (EditorPhotoTarget, [PHPickerResult])?
    @State private var error: String?
    @State private var inspector: EditorInspector?
    @State private var precise = false
    @State private var viewZoom: CGFloat = 1
    @State private var viewOffset = CGSize.zero
    @State private var navigatingCanvas = false
    @GestureState private var viewDrag = CGSize.zero
    @State private var textComposer: CollageTextLayer?
    @AppStorage(Preferences.askMetadata) private var askMetadata = true
    @State private var metadata = MetadataChoice()
    @State private var showingMetadata = false
    @State private var previewPending = false
    @State private var showingPreview = false
    private let originalCanvasSize: CGSize

    init(draft: CollageDraft) {
        _draft = State(initialValue: draft)
        _selectedID = State(initialValue: draft.cells.first?.id)
        _sourceLifetime = StateObject(wrappedValue: EditorSourceLifetime(photos: draft.metadataPhotos + draft.usedPhotos))
        originalCanvasSize = draft.canvasSize
    }

    var body: some View {
        editorContent
            .background(NavigationLink(isActive: $showingPreview) {
                ExportView(draft: draft, metadata: $metadata)
            } label: { EmptyView() }.hidden())
            .navigationTitle("编辑拼图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if viewZoom != 1 {
                        Button(navigatingCanvas ? "返回编辑" : "移动视野") { navigatingCanvas.toggle() }
                            .accessibilityIdentifier("view-pan")
                    }
                    Button {
                        viewZoom = viewZoom < 4 ? viewZoom * 2 : 1
                        viewOffset = .zero
                        navigatingCanvas = viewZoom != 1
                    } label: { Text("\(Int(viewZoom * 100))%").monospacedDigit() }
                    .accessibilityLabel("工作区缩放")
                    .accessibilityValue("\(Int(viewZoom)) 倍")
                    .accessibilityHint("依次切换适合屏幕、两倍、四倍视野")
                    .accessibilityIdentifier("view-zoom")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        finishGesture()
                        if askMetadata { showingMetadata = true }
                        else { metadata = MetadataChoice(); showingPreview = true }
                    } label: {
                        Label("预览导出", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("export-preview")
                }
            }
            .sheet(isPresented: $showingMetadata, onDismiss: {
                if previewPending { previewPending = false; showingPreview = true }
            }) {
                MetadataSelectionView(draft: draft, choice: metadata) { choice in
                    metadata = choice
                    previewPending = true
                    showingMetadata = false
                }
            }
            .sheet(item: $textComposer) { layer in
                CollageTextComposer(layer: layer, canvasSize: draft.canvasSize, onSave: { edited in
                    if let index = draft.textLayers.firstIndex(where: { $0.id == edited.id }) {
                        draft.textLayers[index] = edited
                    } else { draft.textLayers.append(edited) }
                }, onDelete: { id in draft.textLayers.removeAll { $0.id == id } })
            }
            .sheet(item: $sourceTarget, onDismiss: presentRequestedPicker) { target in
                sourceChooser(target: target)
            }
            .sheet(item: $pickerTarget, onDismiss: loadPendingSelection) { target in
                PhotoPicker(count: 1) { results in
                    pendingSelection = (target, results)
                    pickerTarget = nil
                }
            }
            .alert("无法选择照片", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
            .onChange(of: mode) { newMode in
                finishGesture()
                if newMode == .mask { backgroundEditing = false }
                swapping = false
                swapFirstID = nil
            }
            .onChange(of: aspectRatio) { preset in
                guard let ratio = preset.value(original: originalCanvasSize) else { return }
                finishGesture()
                let edge = max(draft.canvasSize.width, draft.canvasSize.height)
                draft.canvasSize = ratio >= 1
                    ? CGSize(width: edge, height: max(1, (edge / ratio).rounded()))
                    : CGSize(width: max(1, (edge * ratio).rounded()), height: edge)
            }
            .disabled(selectionLoader.isLoading)
            .accessibilityHidden(selectionLoader.isLoading)
            .overlay { loadingOverlay }
            .onDisappear { selectionLoader.cancel() }
    }

    private var editorContent: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                GeometryReader { stage in
                    workspace(available: stage.size)
                }
                if let inspector {
                    VStack(spacing: 0) {
                        HStack {
                            Text(inspector.rawValue).font(.headline).accessibilityIdentifier("inspector-heading")
                            Spacer()
                            Button("收起") { closeInspector() }.accessibilityIdentifier("inspector-close")
                        }.padding(.horizontal).frame(height: 40)
                        ScrollView { inspectorControls(inspector).padding(.horizontal).padding(.bottom) }
                            .id(inspector)
                    }
                    .frame(height: min(320, proxy.size.height * 0.40))
                }
                Divider()
                toolDock
            }
        }
    }

    private func workspace(available: CGSize) -> some View {
        let width = max(1, min(available.width, available.height * draft.ratio)) * viewZoom
        let size = CGSize(width: width, height: width / draft.ratio)
        func bounded(_ offset: CGSize) -> CGSize {
            let x = max(0, (size.width - available.width) / 2)
            let y = max(0, (size.height - available.height) / 2)
            return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
        }
        let origin = bounded(viewOffset)
        let offset = bounded(CGSize(width: origin.width + viewDrag.width, height: origin.height + viewDrag.height))
        return ZStack {
            Color(uiColor: .secondarySystemFill)
            ZStack(alignment: .topLeading) {
                backgroundLayer(size: size)
                ForEach(Array(draft.cells.enumerated()), id: \.element.id) { index, cell in
                    let frame = CollageGeometry.frame(cell: cell, canvas: size,
                                                      gap: draft.gap * size.width / draft.canvasSize.width)
                    photoCell(cell, index: index, size: frame.size, canvas: size)
                        .position(x: frame.midX, y: frame.midY)
                        .allowsHitTesting(!backgroundEditing)
                }
                CollageTextOverlay(layers: $draft.textLayers, canvasSize: draft.canvasSize, onEdit: { textComposer = $0 })
                    .frame(width: size.width, height: size.height)
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "editor-canvas-space")
            .clipped()
            .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
            .offset(offset)
            .allowsHitTesting(!navigatingCanvas)
            if navigatingCanvas {
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .updating($viewDrag) { drag, state, _ in state = drag.translation }
                        .onEnded { drag in
                            viewOffset = bounded(CGSize(width: origin.width + drag.translation.width,
                                                        height: origin.height + drag.translation.height))
                        })
            }
        }
        .frame(width: available.width, height: available.height)
        .clipped()
        .contentShape(Rectangle())
        .overlay(alignment: .bottomLeading) {
            if swapping || draft.cells.isEmpty && draft.textLayers.isEmpty || navigatingCanvas {
                Text(navigatingCanvas ? "拖动查看画布，点「返回编辑」调整内容" : swapping ? instructions : "点「蒙版」添加区块，或直接加文字")
                    .font(.caption).padding(8).background(.regularMaterial, in: Capsule()).padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    private func backgroundLayer(size: CGSize) -> some View {
        ZStack {
            draft.background.color.color
            if let photo = draft.background.photo {
                photoImage(photo, transform: draft.background.transform, size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .overlay {
            if backgroundEditing {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false)
            }
        }
        .overlay {
            if backgroundEditing {
                EditorTouchSurface(shape: .rectangle, onBegin: {}, onUpdate: { update in
                    guard mode == .photo, draft.background.photo != nil, !swapping else { return }
                    applyPhotoGesture(target: .background, size: size, update: update)
                }, onEnd: { _ in finishGesture() })
            }
        }
        .onChange(of: draft.canvasSize) { _ in revalidateGeometry() }
        .onChange(of: draft.gap) { _ in revalidateGeometry() }
        .onChange(of: draft.cells.map(\.rect)) { _ in revalidateGeometry() }
        .onChange(of: draft.cells.map(\.shape)) { _ in revalidateGeometry() }
        .onAppear { revalidateGeometry() }
    }

    private func photoImage(_ photo: PhotoInput, transform: PhotoTransform, size: CGSize) -> some View {
        let geometry = CollageGeometry.placement(source: photo.pixelSize, cell: size, transform: transform)
        return Image(uiImage: photo.thumbnail)
            .resizable()
            .frame(width: geometry.imageSize.width, height: geometry.imageSize.height)
            .rotationEffect(.radians(geometry.angle))
            .offset(geometry.offset)
            .accessibilityHidden(true)
    }

    private func photoCell(_ cell: CollageCell, index: Int, size: CGSize, canvas: CGSize) -> some View {
        let highlighted = !backgroundEditing && (swapping ? swapFirstID == cell.id : selectedID == cell.id)
        let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: draft.gap * canvas.width / draft.canvasSize.width)
        let touchRegion = CGRect(x: -frame.minX, y: -frame.minY, width: canvas.width, height: canvas.height)
        return ZStack {
            if let photo = cell.photo {
                photoImage(photo, transform: cell.transform, size: size)
            } else {
                MaskOutline(shape: cell.shape).fill(Color.secondary.opacity(0.10))
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: max(12, min(28, min(size.width, size.height) / 3))))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(MaskOutline(shape: cell.shape))
        .contentShape(MaskOutline(shape: cell.shape))
        .overlay {
            if highlighted {
                MaskOutline(shape: cell.shape)
                    .stroke(swapping ? Color.orange : Color.accentColor, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            EditorTouchSurface(shape: cell.shape, additionalTouchRegion: touchRegion, onBegin: {
                if !swapping && !backgroundEditing { selectedID = cell.id }
            }, onUpdate: { update in
                guard !swapping, !backgroundEditing, resizingID == nil, let current = cellIndex(cell.id) else { return }
                if mode == .mask {
                    var rect = draft.cells[current].rect
                    rect.origin.x += (update.current.x - update.previous.x) / canvas.width
                    rect.origin.y += (update.current.y - update.previous.y) / canvas.height
                    setMaskRect(rect, id: cell.id)
                } else if mode == .photo, draft.cells[current].photo != nil {
                    applyPhotoGesture(target: .cell(cell.id), size: size, update: update)
                }
            }, onEnd: { tapped in
                finishGesture()
                if tapped { selectCell(cell.id) }
            })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(index + 1) 格\(cell.photo == nil ? "空蒙版" : "照片")")
        .accessibilityValue(highlighted ? "已选择" : "未选择")
        .accessibilityHint(swapping ? "轻点选择要交换的照片" : "轻点选择后，可用下方控件精确调整")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { selectCell(cell.id) }
        .accessibilityIdentifier("cell-\(index)")
        .overlay(alignment: .bottomTrailing) {
            if mode == .mask && highlighted {
                resizeHandle(id: cell.id, canvas: canvas)
            }
        }
    }

    private func resizeHandle(id: UUID, canvas: CGSize) -> some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 32, height: 32)
            .background(Color.accentColor, in: Circle())
            .contentShape(Rectangle())
            .overlay {
                EditorTouchSurface(shape: .rectangle, onBegin: {
                    finishGesture()
                    resizingID = id
                }, onUpdate: { update in
                    guard let index = cellIndex(id) else { return }
                    var rect = draft.cells[index].rect
                    rect.size.width += (update.current.x - update.previous.x) / canvas.width
                    rect.size.height += (update.current.y - update.previous.y) / canvas.height
                    setMaskRect(rect, id: id)
                }, onEnd: { _ in finishGesture() })
            }
            .accessibilityLabel("拖动调整蒙版宽高")
            .accessibilityHint("也可使用下方蒙版宽度与高度输入框")
            .accessibilityIdentifier("mask-resize")
    }

    private var toolDock: some View {
        HStack(spacing: 0) {
            ForEach(EditorInspector.allCases, id: \.self) { item in
                Button {
                    if inspector == item { closeInspector(); return }
                    finishGesture()
                    navigatingCanvas = false; precise = false; inspector = item
                    switch item {
                    case .photo: mode = .photo; backgroundEditing = false
                    case .mask: mode = .mask; backgroundEditing = false
                    case .background: mode = .photo; backgroundEditing = draft.background.photo != nil
                    case .canvas: break
                    }
                } label: { toolLabel(item.rawValue, item.icon) }
                .foregroundStyle(inspector == item ? Color.accentColor : .primary)
                .accessibilityIdentifier("tool-\(item.key)")
            }
            Button {
                closeInspector(); navigatingCanvas = false
                textComposer = CollageTextLayer(fontSize: draft.canvasSize.width * 0.07)
            } label: { toolLabel("加文字", "textformat") }
            .accessibilityIdentifier("tool-text")
        }.buttonStyle(.plain)
    }

    private func toolLabel(_ title: String, _ image: String) -> some View {
        VStack(spacing: 3) { Image(systemName: image); Text(title).font(.caption) }
            .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
    }

    private func closeInspector() { inspector = nil; precise = false }

    @ViewBuilder private func inspectorControls(_ item: EditorInspector) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch item {
            case .photo:
                selectionControls
                if activePhoto != nil {
                    precisionToggle
                    if precise { photoControls }
                }
            case .mask:
                maskActions
                if let index = selectedIndex {
                    precisionToggle
                    if precise { maskControls(index: index) }
                }
            case .background:
                backgroundControls
                if backgroundEditing { precisionToggle; if precise { photoControls } }
            case .canvas: canvasControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var precisionToggle: some View {
        Button(precise ? "收起精确调整" : "精确调整") { precise.toggle() }
            .accessibilityIdentifier("precision-toggle")
    }

    private var selectionControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(backgroundEditing ? "背景照片" : selectedIndex.map { "第 \($0 + 1) 个蒙版" } ?? "未选择蒙版")
                    .font(.headline)
                Spacer()
                Button {
                    finishGesture()
                    backgroundEditing = false
                    swapping.toggle()
                    swapFirstID = nil
                    closeInspector()
                } label: {
                    Label(swapping ? "取消交换" : "交换照片", systemImage: "arrow.left.arrow.right")
                }
                .disabled(draft.cells.count < 2)
                .accessibilityIdentifier("swap")
                .accessibilityValue(swapping ? "正在选择交换照片" : "未开启")
            }
            if !draft.cells.isEmpty {
                Picker("选择蒙版", selection: Binding<UUID?>(get: { selectedID }, set: { id in
                    if let id { selectCell(id) }
                })) {
                    ForEach(Array(draft.cells.enumerated()), id: \.element.id) { index, cell in
                        Text("第 \(index + 1) 个\(cell.photo == nil ? "（空）" : "")").tag(Optional(cell.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("mask-selection")
            }
            if let id = selectedID, !backgroundEditing {
                Button {
                    finishGesture()
                    sourceTarget = .cell(id)
                } label: {
                    Label("选择或替换照片", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("mask-fill")
            }
        }
    }

    private var photoControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("照片适配", selection: Binding(get: { activeTransform.fit }, set: { fit in
                updateActive { $0.fit = fit }
            })) {
                Text("完整显示").tag(PhotoFit.contain)
                Text("填满蒙版").tag(PhotoFit.cover)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("photo-fit")
            precisionSlider(title: "缩放", value: transformBinding(\.zoom),
                            range: CollageGeometry.zoomRange,
                            display: String(format: "%.2f×", activeTransform.zoom), identifier: "zoom-slider")
            HStack {
                Button("缩小一半") { updateActive { $0.zoom /= 2 } }
                    .accessibilityIdentifier("zoom-half")
                Spacer()
                Button("放大一倍") { updateActive { $0.zoom *= 2 } }
                    .accessibilityIdentifier("zoom-double")
            }
            numberField("缩放倍数", value: transformBinding(\.zoom), identifier: "zoom-value")
            precisionSlider(title: "旋转", value: Binding(get: { activeTransform.angle * 180 / .pi }, set: { value in
                updateActive { $0.angle = value * .pi / 180 }
            }), range: -180...180,
                            display: String(format: "%.1f°", activeTransform.angle * 180 / .pi), identifier: "rotation-slider")
            numberField("旋转角度（°）", value: Binding(get: { activeTransform.angle * 180 / .pi }, set: { value in
                updateActive { $0.angle = value * .pi / 180 }
            }), identifier: "rotation-value")
            photoOffsetControl(horizontal: true)
            photoOffsetControl(horizontal: false)
            Button {
                if let target = activeTarget {
                    setTransform(PhotoTransform(fit: backgroundEditing ? .cover : .contain), for: target)
                }
                finishGesture()
            } label: {
                Label(backgroundEditing ? "复位背景照片" : "复位当前照片", systemImage: "arrow.counterclockwise")
            }
            .accessibilityIdentifier("reset")
            Text("照片可部分移出蒙版、缩小或旋转；始终保留可找回的可见区域。缩放范围为 0.1–8×，完整显示 / 填满决定 1× 基准。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(swapping)
    }

    private func photoOffsetControl(horizontal: Bool) -> some View {
        let current = Double(horizontal ? activeTransform.offset.width : activeTransform.offset.height)
        let binding = Binding<Double>(get: {
            Double(horizontal ? activeTransform.offset.width : activeTransform.offset.height)
        }, set: { value in
            updateActive {
                if horizontal { $0.offset.width = CGFloat(value) }
                else { $0.offset.height = CGFloat(value) }
            }
        })
        return VStack(spacing: 8) {
            precisionSlider(title: horizontal ? "水平平移" : "垂直平移", value: binding,
                            range: -8...8,
                            display: String(format: "%+.1f%%", current * 100),
                            identifier: horizontal ? "horizontal-offset-slider" : "vertical-offset-slider")
            numberField(horizontal ? "水平位置（%）" : "垂直位置（%）",
                        value: Binding(get: { binding.wrappedValue * 100 }, set: { binding.wrappedValue = $0 / 100 }),
                        identifier: horizontal ? "photo-x" : "photo-y")
        }
    }

    private func maskControls(index: Int) -> some View {
        let cell = draft.cells[index]
        return VStack(alignment: .leading, spacing: 14) {
            Picker("蒙版形状", selection: Binding(get: {
                cellIndex(cell.id).map { draft.cells[$0].shape.kind } ?? .rectangle
            }, set: { kind in
                guard let current = cellIndex(cell.id) else { return }
                draft.cells[current].shape = MaskShape(kind: kind, points: kind == .polygon ? cell.shape.points : nil)
            })) {
                Text("矩形").tag(MaskKind.rectangle)
                Text("圆角").tag(MaskKind.rounded)
                Text("椭圆").tag(MaskKind.ellipse)
                if cell.shape.kind == .polygon { Text("多边形").tag(MaskKind.polygon) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("mask-shape")
            maskDimensionControl(id: cell.id, component: .x)
            maskDimensionControl(id: cell.id, component: .y)
            maskDimensionControl(id: cell.id, component: .width)
            maskDimensionControl(id: cell.id, component: .height)
            HStack {
                Button("下移一层") { reorderSelected(by: -1) }
                    .disabled(index == 0)
                    .accessibilityIdentifier("mask-backward")
                Spacer()
                Button("上移一层") { reorderSelected(by: 1) }
                    .disabled(index == draft.cells.count - 1)
                    .accessibilityIdentifier("mask-forward")
            }
            Text("拖动蒙版改变位置，拖动右下角圆形手柄改变宽高。尺寸为画布的 4–200%；可部分超出画布，但保留可见区域。照片会同步约束，避免移丢。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(swapping)
    }

    private func maskDimensionControl(id: UUID, component: EditorRectComponent) -> some View {
        let binding = Binding<Double>(get: {
            guard let index = cellIndex(id) else { return 0 }
            return Double(component.value(in: draft.cells[index].rect)) * 100
        }, set: { value in
            guard value.isFinite, let index = cellIndex(id) else { return }
            finishGesture()
            var rect = draft.cells[index].rect
            component.set(CGFloat(value / 100), in: &rect)
            setMaskRect(rect, id: id)
        })
        let value = binding.wrappedValue
        return VStack(spacing: 8) {
            precisionSlider(title: component.title, value: binding,
                            range: component.isSize ? 4...200 : -200...100,
                            display: String(format: "%.1f%%", value), identifier: "mask-\(component.rawValue)-slider")
            numberField("\(component.title)（%）", value: binding, identifier: "mask-\(component.rawValue)")
        }
    }

    private var maskActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Menu {
                Button("矩形蒙版") { addMask(shape: .rectangle) }
                Button("圆角蒙版") { addMask(shape: .rounded) }
                Button("椭圆蒙版") { addMask(shape: .ellipse) }
            } label: {
                Label("添加蒙版（\(draft.cells.count)/\(draft.targetCount)）", systemImage: "plus.rectangle")
            }
            .disabled(draft.cells.count >= draft.targetCount)
            .accessibilityIdentifier("mask-add")
            if let index = selectedIndex {
                if draft.cells[index].photo != nil {
                    Button("清空当前蒙版照片") {
                        finishGesture()
                        draft.cells[index].photo = nil
                        draft.cells[index].transform = PhotoTransform()
                    }
                    .accessibilityIdentifier("mask-clear")
                }
                Button(role: .destructive) { removeSelectedMask() } label: {
                    Label("移除当前蒙版", systemImage: "trash")
                }
                .accessibilityIdentifier("mask-remove")
            }
        }
    }

    private var canvasControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("画布").font(.headline)
            TextField("作品名称", text: $draft.title)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("canvas-title")
            Text("原生尺寸：\(String(format: "%.0f", Double(draft.canvasSize.width))) × \(String(format: "%.0f", Double(draft.canvasSize.height))) 像素")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("canvas-dimensions")
            numberField("宽度（像素）", value: canvasDimension(horizontal: true), identifier: "canvas-width")
            numberField("高度（像素）", value: canvasDimension(horizontal: false), identifier: "canvas-height")
            Picker("画幅", selection: $aspectRatio) {
                ForEach(EditorAspectRatio.allCases) { ratio in Text(ratio.title).tag(ratio) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("aspect-ratio")
            precisionSlider(title: "蒙版间距", value: Binding(get: { Double(draft.gap) }, set: { value in
                guard value.isFinite, value >= 0 else { return }
                draft.gap = CGFloat(value)
            }), range: 0...max(100, max(Double(draft.gap), Double(min(draft.canvasSize.width, draft.canvasSize.height) * 0.1))),
                            display: String(format: "%.0f 像素", Double(draft.gap)), identifier: "gap-slider")
            Text("更改画布不会重置蒙版或照片。导出最长边超过 4096 像素时会等比缩小。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var backgroundControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("画布背景").font(.headline)
            ColorPicker("背景颜色", selection: Binding(get: { draft.background.color.color }, set: { color in
                draft.background.color = CanvasColor(color: color)
            }), supportsOpacity: false)
            .accessibilityIdentifier("background-color")
            HStack(spacing: 16) {
                backgroundSwatch("白色", color: CanvasColor(), identifier: "background-white")
                backgroundSwatch("黑色", color: CanvasColor(red: 0, green: 0, blue: 0), identifier: "background-black")
                backgroundSwatch("米色", color: CanvasColor(red: 0.95, green: 0.91, blue: 0.82), identifier: "background-cream")
            }
            Button {
                finishGesture()
                sourceTarget = .background
            } label: {
                Label(draft.background.photo == nil ? "选择背景照片" : "替换背景照片", systemImage: "photo")
            }
            .accessibilityIdentifier("background-photo")
            if draft.background.photo != nil {
                Button(backgroundEditing ? "返回蒙版照片编辑" : "调整背景照片") {
                    finishGesture()
                    mode = .photo
                    backgroundEditing.toggle()
                    swapping = false
                    swapFirstID = nil
                }
                .accessibilityIdentifier("background-edit")
                Button(role: .destructive) {
                    finishGesture()
                    draft.background.photo = nil
                    draft.background.transform = PhotoTransform(fit: .cover)
                    backgroundEditing = false
                } label: {
                    Label("移除背景照片", systemImage: "xmark.circle")
                }
                .accessibilityIdentifier("background-remove")
            }
        }
    }

    private func backgroundSwatch(_ title: String, color: CanvasColor, identifier: String) -> some View {
        Button { draft.background.color = color } label: {
            VStack(spacing: 4) {
                Circle().fill(color.color).frame(width: 28, height: 28)
                    .overlay(Circle().stroke(Color.secondary, lineWidth: 1))
                Text(title).font(.caption)
            }
        }
        .accessibilityIdentifier(identifier)
        .accessibilityValue(draft.background.color == color ? "已选择" : "未选择")
    }

    private func precisionSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>, display: String, identifier: String) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(display).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Slider(value: value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(display)
                .accessibilityIdentifier(identifier)
        }
    }

    private func numberField(_ title: String, value: Binding<Double>, identifier: String) -> some View {
        EditorNumberField(title: title, value: value, identifier: identifier)
    }

    private func canvasDimension(horizontal: Bool) -> Binding<Double> {
        Binding(get: { Double(horizontal ? draft.canvasSize.width : draft.canvasSize.height) }, set: { value in
            guard value.isFinite, value >= 1 else { return }
            finishGesture()
            if horizontal { draft.canvasSize.width = CGFloat(value.rounded()) }
            else { draft.canvasSize.height = CGFloat(value.rounded()) }
            aspectRatio = .custom
        })
    }

    private func sourceChooser(target: EditorPhotoTarget) -> some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("素材可重复用于多个蒙版，也可用作背景；替换或移除蒙版不会删除素材。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button {
                        requestedPicker = target
                        sourceTarget = nil
                    } label: {
                        Label("从系统相册选择", systemImage: "photo.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("source-system-picker")
                    if draft.photos.isEmpty {
                        Text("暂无素材，请从系统相册选择一张照片。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(draft.photos.enumerated()), id: \.element.id) { index, photo in
                        Button {
                            assignPhoto(photo, to: target)
                            sourceTarget = nil
                        } label: {
                            HStack(spacing: 14) {
                                Image(uiImage: photo.thumbnail).resizable().scaledToFill()
                                    .frame(width: 76, height: 76).clipped()
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("照片 \(index + 1)").font(.headline)
                                    Text("\(Int(photo.pixelSize.width)) × \(Int(photo.pixelSize.height))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.turn.down.right")
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("使用照片 \(index + 1)")
                        .accessibilityIdentifier("source-photo-\(index)")
                    }
                }
                .padding()
            }
            .navigationTitle(target == .background ? "背景照片" : "选择蒙版照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { sourceTarget = nil }
                        .accessibilityIdentifier("source-cancel")
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder private var loadingOverlay: some View {
        if selectionLoader.isLoading {
            ZStack {
                Color.black.opacity(0.25).ignoresSafeArea()
                VStack(spacing: 20) {
                    Text("正在读取所选图片").font(.headline)
                        .accessibilityIdentifier("picker-loading")
                    ProgressView()
                    Text(selectionLoader.message).multilineTextAlignment(.center)
                    Button("取消读取") { selectionLoader.cancel() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("picker-cancel-loading")
                }
                .padding(24)
                .frame(maxWidth: 360)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16))
                .padding()
            }
        }
    }

    private var selectedIndex: Int? { selectedID.flatMap(cellIndex) }
    private func cellIndex(_ id: UUID) -> Int? { draft.cells.firstIndex { $0.id == id } }
    private var activeTarget: EditorPhotoTarget? { backgroundEditing ? .background : selectedID.map { .cell($0) } }
    private var activePhoto: PhotoInput? {
        backgroundEditing ? draft.background.photo : selectedIndex.flatMap { draft.cells[$0].photo }
    }
    private var activeTransform: PhotoTransform { activeTarget.flatMap { transform(for: $0) } ?? PhotoTransform() }

    private var instructions: String {
        if swapping {
            if let id = swapFirstID, let index = cellIndex(id) {
                return "已选第 \(index + 1) 格，请轻点另一格；再次轻点可取消选择"
            }
            return "请依次轻点要交换的两格照片"
        }
        if mode == .mask { return "蒙版模式：轻点选择 · 拖动移动 · 右下角手柄调整宽高" }
        return backgroundEditing ? "正在调整背景：拖动平移 · 双指缩放和旋转" : "照片模式：轻点选择 · 拖动平移 · 双指缩放和旋转"
    }

    private func transform(for target: EditorPhotoTarget) -> PhotoTransform? {
        switch target {
        case .background: return draft.background.transform
        case .cell(let id): return cellIndex(id).map { draft.cells[$0].transform }
        }
    }

    private func setTransform(_ value: PhotoTransform, for target: EditorPhotoTarget) {
        guard value.zoom.isFinite, value.angle.isFinite,
              value.offset.width.isFinite, value.offset.height.isFinite else { return }
        switch target {
        case .background:
            guard let photo = draft.background.photo else { return }
            draft.background.transform = CollageGeometry.boundedTransform(value, source: photo.pixelSize, cell: draft.canvasSize)
        case .cell(let id):
            guard let index = cellIndex(id), let photo = draft.cells[index].photo else { return }
            let cell = draft.cells[index]
            let frame = CollageGeometry.frame(cell: cell, canvas: draft.canvasSize, gap: draft.gap)
            let visible = frame.intersection(CGRect(origin: .zero, size: draft.canvasSize))
                .offsetBy(dx: -frame.minX, dy: -frame.minY)
            draft.cells[index].transform = CollageGeometry.boundedTransform(value, source: photo.pixelSize,
                                                                           cell: frame.size, shape: cell.shape, visibleRect: visible)
        }
    }

    private func setMaskRect(_ rect: CGRect, id: UUID) {
        guard let index = cellIndex(id) else { return }
        draft.cells[index].rect = CollageGeometry.boundedMaskRect(rect, shape: draft.cells[index].shape,
                                                                 canvas: draft.canvasSize, gap: draft.gap)
        setTransform(draft.cells[index].transform, for: .cell(id))
    }

    private func revalidateGeometry() {
        for cell in draft.cells { setMaskRect(cell.rect, id: cell.id) }
        setTransform(draft.background.transform, for: .background)
    }

    private func transformBinding(_ keyPath: WritableKeyPath<PhotoTransform, Double>) -> Binding<Double> {
        Binding(get: { activeTransform[keyPath: keyPath] }, set: { value in
            updateActive { $0[keyPath: keyPath] = value }
        })
    }

    private func updateActive(_ update: (inout PhotoTransform) -> Void) {
        guard let target = activeTarget else { return }
        finishGesture()
        var value = activeTransform
        update(&value)
        setTransform(value, for: target)
    }

    private func selectCell(_ id: UUID) {
        guard let index = cellIndex(id) else { return }
        finishGesture()
        backgroundEditing = false
        if swapping {
            if let first = swapFirstID, let firstIndex = cellIndex(first) {
                guard first != id else { swapFirstID = nil; return }
                let photo = draft.cells[firstIndex].photo
                let transform = draft.cells[firstIndex].transform
                draft.cells[firstIndex].photo = draft.cells[index].photo
                draft.cells[firstIndex].transform = draft.cells[index].transform
                draft.cells[index].photo = photo
                draft.cells[index].transform = transform
                selectedID = id
                swapFirstID = nil
                swapping = false
                setTransform(draft.cells[firstIndex].transform, for: .cell(first))
                setTransform(draft.cells[index].transform, for: .cell(id))
            } else {
                swapFirstID = id
            }
        } else {
            selectedID = id
        }
    }

    private func applyPhotoGesture(target: EditorPhotoTarget, size: CGSize, update: EditorTouchUpdate) {
        guard let current = transform(for: target) else { return }
        let value = CollageGeometry.applyingGesture(to: current, previous: update.previous, current: update.current,
                                                    scale: update.scale, rotation: update.rotation, cell: size)
        setTransform(value, for: target)
    }

    private func finishGesture() {
        resizingID = nil
    }

    private func addMask(shape: MaskShape) {
        guard draft.cells.count < draft.targetCount else { return }
        finishGesture()
        let offset = CGFloat(draft.cells.count % 4) * 0.04
        let cell = CollageCell(rect: CGRect(x: 0.15 + offset, y: 0.15 + offset, width: 0.6, height: 0.6), shape: shape)
        draft.cells.append(cell)
        selectedID = cell.id
        mode = .mask
        backgroundEditing = false
        swapping = false
        swapFirstID = nil
    }

    private func removeSelectedMask() {
        guard let index = selectedIndex else { return }
        finishGesture()
        draft.cells.remove(at: index)
        selectedID = draft.cells.isEmpty ? nil : draft.cells[min(index, draft.cells.count - 1)].id
        swapping = false
        swapFirstID = nil
    }

    private func reorderSelected(by distance: Int) {
        guard let index = selectedIndex, draft.cells.indices.contains(index + distance) else { return }
        finishGesture()
        draft.cells.swapAt(index, index + distance)
    }

    private func assignPhoto(_ photo: PhotoInput, to target: EditorPhotoTarget) {
        finishGesture()
        sourceLifetime.register([photo])
        if !draft.photos.contains(where: { $0.id == photo.id }) { draft.photos.append(photo) }
        switch target {
        case .background:
            draft.background.photo = photo
            draft.background.transform = PhotoTransform(fit: .cover)
        case .cell(let id):
            guard let index = cellIndex(id) else { return }
            draft.cells[index].photo = photo
            draft.cells[index].transform = PhotoTransform()
            selectedID = id
        }
        mode = .photo
        backgroundEditing = target == .background
        swapping = false
        swapFirstID = nil
        if let value = transform(for: target) { setTransform(value, for: target) }
    }

    private func presentRequestedPicker() {
        guard let target = requestedPicker else { return }
        requestedPicker = nil
        pickerTarget = target
    }

    private func loadPendingSelection() {
        guard let (target, results) = pendingSelection else { return }
        pendingSelection = nil
        guard !results.isEmpty else { return }
        selectionLoader.load(results, count: 1) { result in
            switch result {
            case .success(let photos):
                sourceLifetime.register(photos)
                if let photo = photos.first { assignPhoto(photo, to: target) }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}

private enum EditorInspector: String, CaseIterable {
    case photo = "照片", mask = "蒙版", background = "背景", canvas = "画布"
    var key: String {
        switch self { case .photo: return "photo"; case .mask: return "mask"; case .background: return "background"; case .canvas: return "canvas" }
    }
    var icon: String {
        switch self { case .photo: return "photo"; case .mask: return "square.on.square"; case .background: return "paintbrush"; case .canvas: return "aspectratio" }
    }
}

private enum EditorMode: String, CaseIterable, Identifiable {
    case photo = "照片", mask = "蒙版"
    var id: Self { self }
}

private enum EditorPhotoTarget: Hashable, Identifiable {
    case cell(UUID), background
    var id: Self { self }
}

private struct EditorTouchUpdate {
    let previous: CGPoint
    let current: CGPoint
    let scale: Double
    let rotation: Double
}

/// A single native recognizer owns the full one/two-finger sequence. Coordinates are sampled in
/// the window, never in a moving mask or resize handle; adding/removing a finger only rebases.
private struct EditorTouchSurface: UIViewRepresentable {
    let shape: MaskShape
    var additionalTouchRegion: CGRect? = nil
    let onBegin: () -> Void
    let onUpdate: (EditorTouchUpdate) -> Void
    let onEnd: (Bool) -> Void

    func makeUIView(context: Context) -> EditorTouchView { EditorTouchView() }
    func updateUIView(_ view: EditorTouchView, context: Context) {
        view.shape = shape
        view.input.additionalTouchRegion = additionalTouchRegion
        view.input.onBegin = onBegin
        view.input.onUpdate = onUpdate
        view.input.onEnd = onEnd
    }
}

private final class EditorTouchView: UIView {
    var shape = MaskShape.rectangle
    let input = EditorTouchRecognizer()

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        input.coordinateView = self
        input.delegate = input
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard input.view !== window else { return }
        input.view?.removeGestureRecognizer(input)
        window?.addGestureRecognizer(input)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        shape.path(in: bounds).contains(point)
    }
}

private final class EditorTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private struct Sample: Equatable {
        let first: CGPoint
        let second: CGPoint?
        var center: CGPoint {
            guard let second else { return first }
            return CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
        }
    }

    var onBegin: () -> Void = {}
    var onUpdate: (EditorTouchUpdate) -> Void = { _ in }
    var onEnd: (Bool) -> Void = { _ in }
    weak var coordinateView: UIView?
    var additionalTouchRegion: CGRect?
    private var tracked: [UITouch] = []
    private var previous: Sample?
    private var start = CGPoint.zero
    private var moved = false
    private var receivingFirstTouch = false

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let coordinateView else { return false }
        if tracked.isEmpty && !receivingFirstTouch {
            // Do not compete with controls, text layers, resize handles, or viewport-navigation overlays.
            var hit = touch.view
            while let candidate = hit {
                if candidate === coordinateView {
                    receivingFirstTouch = true
                    return true
                }
                hit = candidate.superview
            }
            return false
        }
        return tracked.count < 2 && (additionalTouchRegion ?? coordinateView.bounds)
            .contains(touch.location(in: coordinateView))
    }

    private func positions() -> Sample? {
        guard let first = tracked.first else { return nil }
        return Sample(first: first.location(in: view?.window),
                      second: tracked.count > 1 ? tracked[1].location(in: view?.window) : nil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let beginning = tracked.isEmpty
        // Set order is irrelevant after insertion: each touch retains its index until it ends.
        tracked.append(contentsOf: touches)
        previous = positions()
        if beginning {
            start = previous?.first ?? .zero
            moved = tracked.count > 1
            state = .began
            onBegin()
        } else {
            moved = true
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        deliverMovement()
    }

    private func deliverMovement() {
        let current = positions()
        guard let coordinateView, let current, let before = previous,
              (before.second == nil) == (current.second == nil) else { previous = current; return }
        guard current != before else { return }
        let oldCenter = before.center, newCenter = current.center
        var scale = 1.0, rotation = 0.0
        if let oldSecond = before.second, let newSecond = current.second {
            let old = CGVector(dx: oldSecond.x - before.first.x, dy: oldSecond.y - before.first.y)
            let new = CGVector(dx: newSecond.x - current.first.x, dy: newSecond.y - current.first.y)
            let oldDistance = hypot(old.dx, old.dy), newDistance = hypot(new.dx, new.dy)
            if oldDistance > 2, newDistance > 2 {
                scale = Double(newDistance / oldDistance)
                rotation = Double(atan2(old.dx * new.dy - old.dy * new.dx, old.dx * new.dx + old.dy * new.dy))
            }
        }
        if hypot(newCenter.x - start.x, newCenter.y - start.y) >= 3 { moved = true }
        previous = current // Rebase even when the model clamps the requested movement.
        state = .changed
        onUpdate(EditorTouchUpdate(previous: coordinateView.convert(oldCenter, from: view?.window),
                                   current: coordinateView.convert(newCenter, from: view?.window), scale: scale, rotation: rotation))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        deliverMovement()
        tracked.removeAll { touches.contains($0) }
        previous = positions()
        if tracked.isEmpty {
            let tapped = !moved
            state = .ended
            onEnd(tapped)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
        onEnd(false)
    }

    override func reset() {
        super.reset()
        tracked.removeAll(keepingCapacity: true)
        previous = nil
        moved = false
        receivingFirstTouch = false
    }
}

private enum EditorRectComponent: String {
    case x, y, width, height
    var isSize: Bool { self == .width || self == .height }
    var title: String {
        switch self {
        case .x: return "蒙版 X"
        case .y: return "蒙版 Y"
        case .width: return "蒙版宽度"
        case .height: return "蒙版高度"
        }
    }
    func value(in rect: CGRect) -> CGFloat {
        switch self {
        case .x: return rect.origin.x
        case .y: return rect.origin.y
        case .width: return rect.width
        case .height: return rect.height
        }
    }
    func set(_ value: CGFloat, in rect: inout CGRect) {
        switch self {
        case .x: rect.origin.x = value
        case .y: rect.origin.y = value
        case .width: rect.size.width = value
        case .height: rect.size.height = value
        }
    }
}

private enum EditorAspectRatio: String, CaseIterable, Identifiable {
    case original, custom, square, fourThree, threeFour, threeTwo, twoThree, sixteenNine, nineSixteen
    var id: Self { self }
    var title: String {
        switch self {
        case .original: return "模板默认"
        case .custom: return "自定义尺寸"
        case .square: return "1:1"
        case .fourThree: return "4:3"
        case .threeFour: return "3:4"
        case .threeTwo: return "3:2"
        case .twoThree: return "2:3"
        case .sixteenNine: return "16:9"
        case .nineSixteen: return "9:16"
        }
    }
    func value(original: CGSize) -> CGFloat? {
        switch self {
        case .original: return original.width / original.height
        case .custom: return nil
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

/// Keep intermediate typing out of the geometry model. Layout/clamping during each
/// keystroke can replace the formatter's edit buffer and drop digits.
private struct EditorNumberField: View {
    let title: String
    @Binding var value: Double
    let identifier: String
    @State private var text: String
    @FocusState private var focused: Bool

    init(title: String, value: Binding<Double>, identifier: String) {
        self.title = title
        _value = value
        self.identifier = identifier
        _text = State(initialValue: Self.formatted(value.wrappedValue))
    }

    var body: some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer(minLength: 8)
            TextField(title, text: $text)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 140)
                .focused($focused)
                .onSubmit { focused = false }
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
        .onChange(of: focused) { editing in
            if !editing {
                if let number = EditorNumberFormat.decimal.number(from: text), number.doubleValue.isFinite {
                    value = number.doubleValue
                }
                text = Self.formatted(value)
            }
        }
        .onChange(of: value) { number in
            if !focused { text = Self.formatted(number) }
        }
    }

    private static func formatted(_ value: Double) -> String {
        EditorNumberFormat.decimal.string(from: NSNumber(value: value)) ?? ""
    }
}

private enum EditorNumberFormat {
    static let decimal: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 3
        formatter.usesGroupingSeparator = false
        return formatter
    }()
}

// Export navigation must retain every imported source, including replaced photos.
// Only destruction of the editing session releases the registered files.
private final class EditorSourceLifetime: ObservableObject {
    private var urls = Set<URL>()
    init(photos: [PhotoInput]) { register(photos) }
    func register(_ photos: [PhotoInput]) { urls.formUnion(photos.map(\.url)) }
    deinit {
        for url in urls where url.isFileURL { try? FileManager.default.removeItem(at: url) }
    }
}

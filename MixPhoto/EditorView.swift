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
    @State private var gestureSession: EditorGestureSession?
    @State private var resizeSession: EditorResizeSession?
    @State private var sourceTarget: EditorPhotoTarget?
    @State private var pickerTarget: EditorPhotoTarget?
    @State private var requestedPicker: EditorPhotoTarget?
    @State private var pendingSelection: (EditorPhotoTarget, [PHPickerResult])?
    @State private var error: String?
    private let originalCanvasSize: CGSize

    init(draft: CollageDraft) {
        _draft = State(initialValue: draft)
        _selectedID = State(initialValue: draft.cells.first?.id)
        _sourceLifetime = StateObject(wrappedValue: EditorSourceLifetime(photos: draft.metadataPhotos + draft.usedPhotos))
        originalCanvasSize = draft.canvasSize
    }

    var body: some View {
        editorContent
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("编辑拼图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        ExportView(draft: draft)
                    } label: {
                        Label("预览导出", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("export-preview")
                }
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
            let sideBySide = proxy.size.width >= 700 && proxy.size.width > proxy.size.height
            if sideBySide {
                HStack(alignment: .top, spacing: 20) {
                    canvasPanel(available: CGSize(width: max(1, proxy.size.width - 372), height: max(1, proxy.size.height - 90)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    ScrollView { controls.padding(.vertical, 16) }
                        .frame(width: 320)
                }
                .padding(.horizontal, 16)
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        canvasPanel(available: CGSize(width: max(1, min(760, proxy.size.width - 32)),
                                                      height: max(140, min(600, proxy.size.height * 0.52))))
                        controls
                    }
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(16)
                }
            }
        }
    }

    private func canvasPanel(available: CGSize) -> some View {
        let width = min(available.width, available.height * draft.ratio)
        let size = CGSize(width: width, height: width / draft.ratio)
        return VStack(spacing: 10) {
            Text("\(draft.title) · \(draft.cells.count)/\(draft.targetCount) 个蒙版 · \(draft.photos.count) 张素材")
                .font(.subheadline.weight(.medium))
                .accessibilityIdentifier("editor-template")
            ZStack(alignment: .topLeading) {
                backgroundLayer(size: size)
                ForEach(Array(draft.cells.enumerated()), id: \.element.id) { index, cell in
                    let frame = CollageGeometry.frame(cell: cell, canvas: size,
                                                      gap: draft.gap * size.width / draft.canvasSize.width)
                    photoCell(cell, index: index, size: frame.size, canvas: size)
                        .position(x: frame.midX, y: frame.midY)
                        .allowsHitTesting(!backgroundEditing)
                }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "editor-canvas-space")
            .clipped()
            .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
            if draft.cells.isEmpty {
                Text("空白画布：先添加蒙版，再为蒙版选择照片；也可以先设置背景。")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Text(instructions)
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("editor-instructions")
        }
        .frame(maxWidth: .infinity)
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
        .onTapGesture {
            if backgroundEditing { finishGesture() }
        }
        .simultaneousGesture(photoGesture(target: .background, size: size))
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
        .onTapGesture { selectCell(cell.id) }
        .simultaneousGesture(cellGesture(id: cell.id, size: size, canvas: canvas))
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
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("editor-canvas-space")).onChanged { value in
                guard let index = cellIndex(id) else { return }
                if resizeSession?.id != id {
                    finishGesture()
                    resizeSession = EditorResizeSession(id: id, initial: draft.cells[index].rect)
                }
                guard let initial = resizeSession?.initial else { return }
                let width = initial.width + value.translation.width / canvas.width
                let height = initial.height + value.translation.height / canvas.height
                if width.isFinite && width > 0 { draft.cells[index].rect.size.width = width }
                if height.isFinite && height > 0 { draft.cells[index].rect.size.height = height }
            }.onEnded { _ in resizeSession = nil })
            .accessibilityLabel("拖动调整蒙版宽高")
            .accessibilityHint("也可使用下方蒙版宽度与高度输入框")
            .accessibilityIdentifier("mask-resize")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("编辑模式", selection: $mode) {
                ForEach(EditorMode.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("edit-mode")

            selectionControls
            if mode == .photo {
                if activePhoto != nil {
                    photoControls
                } else {
                    Text(selectedIndex == nil ? "请选择蒙版或添加新蒙版。" : "当前蒙版尚未填充，请选择照片。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else if let index = selectedIndex {
                maskControls(index: index)
            }
            maskActions
            Divider()
            canvasControls
            Divider()
            backgroundControls
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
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
                            range: min(0.1, activeTransform.zoom)...max(4, activeTransform.zoom),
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
            }), range: min(-180, activeTransform.angle * 180 / .pi)...max(180, activeTransform.angle * 180 / .pi),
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
            Text("照片可自由移出蒙版、缩小或旋转；露出的区域显示画布背景。完整显示 / 填满只决定 1× 基准，不限制手势。")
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
                            range: min(-2, current)...max(2, current),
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
            Text("拖动蒙版改变位置，拖动右下角圆形手柄改变宽高。位置与尺寸以画布百分比计，可超出画布；照片变换保持不变。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(swapping)
    }

    private func maskDimensionControl(id: UUID, component: EditorRectComponent) -> some View {
        let binding = Binding<Double>(get: {
            guard let index = cellIndex(id) else { return 0 }
            return Double(component.value(in: draft.cells[index].rect)) * 100
        }, set: { value in
            guard value.isFinite, (!component.isSize || value > 0), let index = cellIndex(id) else { return }
            finishGesture()
            component.set(CGFloat(value / 100), in: &draft.cells[index].rect)
        })
        let value = binding.wrappedValue
        return VStack(spacing: 8) {
            precisionSlider(title: component.title, value: binding,
                            range: component.isSize ? min(1, value)...max(100, value) : min(-100, value)...max(100, value),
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
        HStack {
            Text(title).font(.subheadline)
            Spacer(minLength: 8)
            TextField(title, value: value, formatter: EditorNumberFormat.decimal)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 140)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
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
        guard value.zoom.isFinite, value.zoom > 0, value.angle.isFinite,
              value.offset.width.isFinite, value.offset.height.isFinite else { return }
        switch target {
        case .background: draft.background.transform = value
        case .cell(let id):
            if let index = cellIndex(id) { draft.cells[index].transform = value }
        }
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
            } else {
                swapFirstID = id
            }
        } else {
            selectedID = id
        }
    }

    private func cellGesture(id: UUID, size: CGSize, canvas: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("editor-canvas-space"))
            .simultaneously(with: MagnificationGesture())
            .simultaneously(with: RotationGesture())
            .onChanged { value in
                guard !swapping, !backgroundEditing, resizeSession == nil, let index = cellIndex(id) else { return }
                selectedID = id
                if mode == .mask {
                    guard let drag = value.first?.first else { return }
                    if gestureSession?.target != .cell(id) {
                        gestureSession = EditorGestureSession(target: .cell(id), initial: draft.cells[index].transform,
                                                              rect: draft.cells[index].rect)
                    }
                    guard let rect = gestureSession?.rect else { return }
                    draft.cells[index].rect.origin = CGPoint(x: rect.minX + drag.translation.width / canvas.width,
                                                            y: rect.minY + drag.translation.height / canvas.height)
                } else if draft.cells[index].photo != nil {
                    applyPhotoGesture(target: .cell(id), size: size, drag: value.first?.first?.translation,
                                      magnification: value.first?.second.map { Double($0) }, rotation: value.second?.radians)
                }
            }
            .onEnded { _ in finishGesture() }
    }

    private func photoGesture(target: EditorPhotoTarget, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("editor-canvas-space"))
            .simultaneously(with: MagnificationGesture())
            .simultaneously(with: RotationGesture())
            .onChanged { value in
                guard mode == .photo, backgroundEditing, draft.background.photo != nil, !swapping else { return }
                applyPhotoGesture(target: target, size: size, drag: value.first?.first?.translation,
                                  magnification: value.first?.second.map { Double($0) }, rotation: value.second?.radians)
            }
            .onEnded { _ in finishGesture() }
    }

    private func applyPhotoGesture(target: EditorPhotoTarget, size: CGSize, drag: CGSize?, magnification: Double?, rotation: Double?) {
        if gestureSession?.target != target {
            guard let initial = transform(for: target) else { return }
            gestureSession = EditorGestureSession(target: target, initial: initial)
        }
        guard var session = gestureSession else { return }
        if let drag { session.translation = drag }
        if let magnification { session.magnification = magnification }
        if let rotation { session.rotation = rotation }
        gestureSession = session
        var value = session.initial
        value.zoom *= session.magnification
        value.angle += session.rotation
        value.offset.width += session.translation.width / size.width
        value.offset.height += session.translation.height / size.height
        setTransform(value, for: target)
    }

    private func finishGesture() {
        gestureSession = nil
        resizeSession = nil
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

private enum EditorMode: String, CaseIterable, Identifiable {
    case photo = "照片", mask = "蒙版"
    var id: Self { self }
}

private enum EditorPhotoTarget: Hashable, Identifiable {
    case cell(UUID), background
    var id: Self { self }
}

private struct EditorGestureSession {
    let target: EditorPhotoTarget
    let initial: PhotoTransform
    var rect: CGRect?
    var translation = CGSize.zero
    var magnification: Double = 1
    var rotation: Double = 0
}

private struct EditorResizeSession {
    let id: UUID
    let initial: CGRect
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

import SwiftUI
import PhotosUI

struct EditorView: View {
    @StateObject private var document: EditorDocument
    private var draft: CollageDraft {
        get { document.draft }
        nonmutating set { document.draft = newValue }
    }
    @StateObject private var selectionLoader = PhotoSelectionLoader()
    @State private var selectedID: UUID?
    @State private var backgroundEditing = false
    @State private var aspectRatio = EditorAspectRatio.original
    @State private var swapping = false
    @State private var legacyGestureActive = false
    @State private var swapFirstID: UUID?
    @State private var resizingID: UUID?
    @State private var pickerTarget: EditorPhotoTarget?
    @State private var pendingSelection: (EditorPhotoTarget, [PHPickerResult])?
    @State private var error: String?
    @State private var inspector: EditorInspector?
    @State private var activeTool = EditorInspector.mask
    @State private var precise = false
    @State private var showingAdd = false
    @State private var pendingAdd: EditorAddAction?
    @State private var viewZoom: CGFloat = 1
    @State private var viewOffset = CGSize.zero
    @State private var navigatingCanvas = false
    @GestureState private var viewDrag = CGSize.zero
    @State private var textComposer: CollageTextLayer?
    @AppStorage(Preferences.askMetadata) private var askMetadata = true
    @AppStorage(Preferences.autoSaveDraft) private var autoSave = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var metadata = MetadataChoice()
    @State private var showingMetadata = false
    @State private var previewPending = false
    @State private var showingPreview = false
    private let originalCanvasSize: CGSize

    init(draft: CollageDraft) {
        _document = StateObject(wrappedValue: EditorDocument(draft: draft))
        _selectedID = State(initialValue: draft.cells.first?.id)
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
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { document.save() } label: { Image(systemName: "square.and.arrow.down") }
                        .accessibilityLabel("保存草稿").accessibilityIdentifier("draft-save")
                }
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
            .sheet(isPresented: $showingAdd, onDismiss: performPendingAdd) {
                NavigationView {
                    VStack(spacing: 24) {
                        Button("添加文字") { pendingAdd = .text; showingAdd = false }
                            .accessibilityIdentifier("add-text")
                        Button("添加图片（无蒙版）") { pendingAdd = .image; showingAdd = false }
                            .accessibilityIdentifier("add-image")
                        Spacer()
                    }.buttonStyle(.borderedProminent).padding().navigationTitle("添加图层")
                    .toolbar { Button("取消") { showingAdd = false } }
                }.navigationViewStyle(.stack)
            }
            .sheet(item: $textComposer) { layer in
                CollageTextComposer(layer: layer, canvasSize: draft.canvasSize, onSave: { edited in
                    if let index = draft.textLayers.firstIndex(where: { $0.id == edited.id }) {
                        draft.textLayers[index] = edited
                    } else {
                        draft.layerOrder = draft.orderedLayerIDs + [edited.id]
                        draft.textLayers.append(edited)
                    }
                    selectedID = edited.id
                }, onDelete: { id in removeLayer(id) })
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
            .onAppear { document.setAutoSave(autoSave) }
            .onChange(of: autoSave) { document.setAutoSave($0) }
            .onChange(of: scenePhase) { phase in if phase != .active { document.flushAutoSave() } }
            .onChange(of: aspectRatio) { preset in
                guard let ratio = preset.value(original: originalCanvasSize) else { return }
                finishGesture()
                let edge = max(draft.canvasSize.width, draft.canvasSize.height)
                let newSize = ratio >= 1
                    ? CGSize(width: edge, height: max(1, (edge / ratio).rounded()))
                    : CGSize(width: max(1, (edge * ratio).rounded()), height: edge)
                CanvasEditing.resize(&document.draft, insets: UIEdgeInsets(top: (newSize.height - draft.canvasSize.height) / 2,
                                                                          left: (newSize.width - draft.canvasSize.width) / 2,
                                                                          bottom: (newSize.height - draft.canvasSize.height) / 2,
                                                                          right: (newSize.width - draft.canvasSize.width) / 2))
            }
            .disabled(selectionLoader.isLoading)
            .accessibilityHidden(selectionLoader.isLoading)
            .overlay { loadingOverlay }
            .onDisappear { selectionLoader.cancel(); document.flushAutoSave() }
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
                        if inspector == .mask { layersInspector }
                        else {
                            ScrollView { inspectorControls(inspector).padding(.horizontal).padding(.bottom) }
                                .id(inspector)
                        }
                    }
                    .frame(height: min(320, proxy.size.height * 0.40))
                }
                Divider()
                toolDock
                Text(document.status).font(.caption).lineLimit(2).frame(height: 32)
                    .accessibilityIdentifier("draft-status")
            }
        }
    }

    private func workspace(available: CGSize) -> some View {
        let width = max(1, min(max(1, available.width - 48), max(1, available.height - 112) * draft.ratio)) * viewZoom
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
            backgroundLayer(size: size).overlay(alignment: .topLeading) {
                ForEach(draft.orderedLayerIDs, id: \.self) { id in
                    layerView(id, canvas: size).allowsHitTesting(!backgroundEditing)
                }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "editor-canvas-space")
            .clipped()
            .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
            .overlay {
                GeometryReader { _ in
                    if !navigatingCanvas && !swapping {
                        if activeTool == .canvas { canvasHandles(size: size) }
                        else if !backgroundEditing { selectedOutline(canvas: size).allowsHitTesting(!legacyGestureActive) }
                    }
                }
            }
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
            if swapping {
                Text(instructions)
                    .font(.caption).padding(8).background(.regularMaterial, in: Capsule()).padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    private func backgroundLayer(size: CGSize) -> some View {
        CanvasBackgroundView(color: UIColor(draft.background.color.color))
        .frame(width: size.width, height: size.height)
        .overlay {
            if let photo = draft.background.photo {
                photoImage(photo, transform: draft.background.transform, size: size)
            }
        }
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
                    guard draft.background.photo != nil, !swapping else { return }
                    applyPhotoGesture(target: .background, size: size, update: update)
                }, onEnd: { _ in finishGesture() })
            }
        }
        .onChange(of: draft.gap) { _ in revalidateGeometry() }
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
        return Color.clear.frame(width: size.width, height: size.height).overlay {
            if let photo = cell.photo {
                photoImage(photo, transform: cell.transform, size: size)
            } else {
                MaskOutline(shape: cell.shape).fill(Color.secondary.opacity(0.10))
                Text("未填充")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(MaskOutline(shape: cell.shape))
        .contentShape(MaskOutline(shape: cell.shape))
        .overlay {
            MaskOutline(shape: cell.shape)
                .stroke(cell.border.color.color, lineWidth: cell.border.width * 2 * canvas.width / draft.canvasSize.width)
                .clipShape(MaskOutline(shape: cell.shape)).allowsHitTesting(false)
        }
        .overlay {
            EditorTouchSurface(shape: cell.shape, additionalTouchRegion: touchRegion, onBegin: {
                legacyGestureActive = true
                if !swapping && !backgroundEditing { selectedID = cell.id }
            }, onUpdate: { update in
                guard !swapping, !backgroundEditing, resizingID == nil, let current = cellIndex(cell.id) else { return }
                if activeTool != .photo {
                    var rect = CanvasEditing.scaledMaskRect(draft.cells[current].rect, by: CGFloat(update.scale))
                    let delta = rotated(CGSize(width: update.current.x - update.previous.x,
                                               height: update.current.y - update.previous.y), by: cell.angle)
                    rect.origin.x += delta.width / canvas.width
                    rect.origin.y += delta.height / canvas.height
                    draft.cells[current].angle = normalizedAngle(cell.angle + update.rotation)
                    setMaskRect(rect, id: cell.id)
                } else if draft.cells[current].photo != nil {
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
        .rotationEffect(.radians(cell.angle))
    }

    @ViewBuilder private func layerView(_ id: UUID, canvas: CGSize) -> some View {
        if let index = cellIndex(id) {
            let cell = draft.cells[index]
            let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: draft.gap * canvas.width / draft.canvasSize.width)
            photoCell(cell, index: index, size: frame.size, canvas: canvas)
                .position(x: frame.midX, y: frame.midY)
        } else if let layer = draft.imageLayers.first(where: { $0.id == id }) {
            let size = CGSize(width: layer.size.width * canvas.width / draft.canvasSize.width,
                              height: layer.size.height * canvas.height / draft.canvasSize.height)
            Color.clear.frame(width: size.width, height: size.height)
                .overlay { Image(uiImage: layer.photo.thumbnail).resizable().frame(width: size.width, height: size.height) }
                .overlay(layerTouch(id, size: size, angle: layer.angle, canvas: canvas))
                .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
                .accessibilityLabel("图片图层").accessibilityIdentifier("imageLayer-\(id.uuidString)")
                .rotationEffect(.radians(layer.angle))
                .position(x: layer.center.x * canvas.width, y: layer.center.y * canvas.height)
        } else if let layer = draft.textLayers.first(where: { $0.id == id }) {
            let intrinsic = CollageTextRenderer.size(of: layer, canvasSize: draft.canvasSize)
            let size = CGSize(width: intrinsic.width * layer.scale * canvas.width / draft.canvasSize.width,
                              height: intrinsic.height * layer.scale * canvas.height / draft.canvasSize.height)
            CollageTextGlyphs(layer: layer, canvasSize: draft.canvasSize)
                .frame(width: size.width, height: size.height)
                .overlay(layerTouch(id, size: size, angle: layer.angle, canvas: canvas))
                .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
                .accessibilityLabel("文字：\(layer.text)").accessibilityIdentifier("textLayer-\(id.uuidString)")
                .rotationEffect(.radians(layer.angle))
                .position(x: layer.center.x * canvas.width, y: layer.center.y * canvas.height)
        }
    }

    private func layerTouch(_ id: UUID, size: CGSize, angle: Double, canvas: CGSize) -> some View {
        EditorTouchSurface(shape: .rectangle, onBegin: { legacyGestureActive = true; selectedID = id }, onUpdate: { update in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let old = CGSize(width: update.previous.x - center.x, height: update.previous.y - center.y)
            let turned = rotated(old, by: update.rotation)
            let local = CGSize(width: update.current.x - center.x - turned.width * update.scale,
                               height: update.current.y - center.y - turned.height * update.scale)
            moveLayer(id, by: rotated(local, by: angle), canvas: canvas)
            scaleLayer(id, by: update.scale)
            rotateLayer(id, by: update.rotation)
        }, onEnd: { _ in finishGesture() })
    }

    private struct SelectionFrame {
        var center: CGPoint
        var size: CGSize
        var angle: Double
        var photo: Bool = false
    }

    private func selectionFrame(canvas: CGSize) -> SelectionFrame? {
        guard let id = selectedID else { return nil }
        if let index = cellIndex(id) {
            let cell = draft.cells[index]
            let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: draft.gap * canvas.width / draft.canvasSize.width)
            if activeTool == .photo, let photo = cell.photo {
                let placement = CollageGeometry.placement(source: photo.pixelSize, cell: frame.size, transform: cell.transform)
                let offset = rotated(placement.offset, by: cell.angle)
                return SelectionFrame(center: CGPoint(x: frame.midX + offset.width, y: frame.midY + offset.height),
                                      size: placement.imageSize, angle: cell.angle + placement.angle, photo: true)
            }
            return SelectionFrame(center: CGPoint(x: frame.midX, y: frame.midY), size: frame.size, angle: cell.angle)
        }
        if let layer = draft.imageLayers.first(where: { $0.id == id }) {
            return SelectionFrame(center: CGPoint(x: layer.center.x * canvas.width, y: layer.center.y * canvas.height),
                                  size: CGSize(width: layer.size.width * canvas.width / draft.canvasSize.width,
                                               height: layer.size.height * canvas.height / draft.canvasSize.height), angle: layer.angle)
        }
        if let layer = draft.textLayers.first(where: { $0.id == id }) {
            let size = CollageTextRenderer.size(of: layer, canvasSize: draft.canvasSize)
            return SelectionFrame(center: CGPoint(x: layer.center.x * canvas.width, y: layer.center.y * canvas.height),
                                  size: CGSize(width: size.width * layer.scale * canvas.width / draft.canvasSize.width,
                                               height: size.height * layer.scale * canvas.height / draft.canvasSize.height), angle: layer.angle)
        }
        return nil
    }

    private func selectionInteractionPath(_ id: UUID, center: CGPoint, canvas: CGSize) -> Path? {
        guard let index = cellIndex(id) else { return nil }
        let cell = draft.cells[index]
        let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: draft.gap * canvas.width / draft.canvasSize.width)
        return Path(cell.shape.path(in: frame))
            .applying(CollageGeometry.rotation(around: CGPoint(x: frame.midX, y: frame.midY), by: cell.angle))
            .applying(CGAffineTransform(translationX: -center.x, y: -center.y))
    }

    @ViewBuilder private func selectedOutline(canvas: CGSize) -> some View {
        if let id = selectedID, let frame = selectionFrame(canvas: canvas) {
            let isMask = cellIndex(id) != nil && !frame.photo
            TransformSelectionBox(size: frame.size, angle: frame.angle, tint: isMask ? .cyan : .white,
                                  identifier: frame.photo ? "photo-selection" : isMask ? "mask-selection-box" : "layer-selection",
                                  onResizeEdge: isMask ? { edge, delta in
                                      resizeMaskEdge(id, edge: edge, delta: delta, canvas: canvas)
                                  } : nil,
                                  interactionPath: selectionInteractionPath(id, center: frame.center, canvas: canvas),
                                  onMove: { delta in moveSelection(id, by: delta, canvas: canvas) },
                                  onScale: { factor in scaleSelection(id, by: factor) },
                                  onRotate: { delta in rotateSelection(id, by: delta) },
                                  onTransform: { previous, current, scale, rotation in
                                      transformSelection(id, previous: previous, current: current,
                                                         scale: scale, rotation: rotation, canvas: canvas)
                                  })
                .position(frame.center)
            if isMask, let index = cellIndex(id) {
                Text("蒙版 \(index + 1)")
                    .font(.caption2).padding(4).background(.regularMaterial, in: Capsule())
                    .position(x: min(canvas.width - 65, max(65, frame.center.x)), y: max(18, frame.center.y - frame.size.height / 2 - 30))
                    .allowsHitTesting(false)
            } else if let layer = draft.textLayers.first(where: { $0.id == id }) {
                Button("编辑文字") { textComposer = layer }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("text-edit")
                    .position(x: min(canvas.width - 65, max(65, frame.center.x)), y: max(18, frame.center.y - frame.size.height / 2 - 30))
            }
        }
    }

    private func moveSelection(_ id: UUID, by delta: CGSize, canvas: CGSize) {
        if let index = cellIndex(id) {
            let cell = draft.cells[index]
            if activeTool == .photo, cell.photo != nil {
                let local = rotated(delta, by: -cell.angle)
                let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: draft.gap * canvas.width / draft.canvasSize.width)
                var value = cell.transform
                value.offset.width += local.width / frame.width
                value.offset.height += local.height / frame.height
                setTransform(value, for: .cell(id))
            } else {
                var rect = cell.rect
                rect.origin.x += delta.width / canvas.width; rect.origin.y += delta.height / canvas.height
                setMaskRect(rect, id: id)
            }
        } else { moveLayer(id, by: delta, canvas: canvas) }
    }

    private func scaleSelection(_ id: UUID, by factor: CGFloat) {
        guard factor.isFinite, factor > 0 else { return }
        if let index = cellIndex(id) {
            if activeTool == .photo, draft.cells[index].photo != nil {
                var value = draft.cells[index].transform
                value.zoom *= Double(factor)
                setTransform(value, for: .cell(id))
            } else {
                setMaskRect(CanvasEditing.scaledMaskRect(draft.cells[index].rect, by: factor), id: id)
            }
        } else { scaleLayer(id, by: Double(factor)) }
    }

    private func rotateSelection(_ id: UUID, by delta: Double) {
        if let index = cellIndex(id) {
            if activeTool == .photo, draft.cells[index].photo != nil {
                var value = draft.cells[index].transform
                value.angle = normalizedAngle(value.angle + delta)
                setTransform(value, for: .cell(id))
            } else {
                draft.cells[index].angle = normalizedAngle(draft.cells[index].angle + delta)
                setMaskRect(draft.cells[index].rect, id: id)
            }
        } else { rotateLayer(id, by: delta) }
    }

    private func resizeMaskEdge(_ id: UUID, edge: TransformSelectionGeometry.Handle, delta: CGSize, canvas: CGSize) {
        guard let index = cellIndex(id) else { return }
        let cell = draft.cells[index]
        let nativeDelta = CGSize(width: delta.width * draft.canvasSize.width / canvas.width,
                                 height: delta.height * draft.canvasSize.height / canvas.height)
        setMaskRect(CanvasEditing.resizedMaskRect(cell.rect, edge: edge, delta: nativeDelta,
                                                  canvas: draft.canvasSize, angle: cell.angle), id: id)
    }

    private func transformSelection(_ id: UUID, previous: CGPoint, current: CGPoint,
                                    scale: CGFloat, rotation: Double, canvas: CGSize) {
        guard scale.isFinite, scale > 0, rotation.isFinite else { return }
        let turned = rotated(CGSize(width: previous.x, height: previous.y), by: rotation)
        func translation(_ appliedScale: CGFloat) -> CGSize {
            CGSize(width: current.x - turned.width * appliedScale,
                   height: current.y - turned.height * appliedScale)
        }
        func moved(_ center: CGPoint, by delta: CGSize) -> CGPoint {
            CGPoint(x: min(1, max(0, center.x + delta.width / canvas.width)),
                    y: min(1, max(0, center.y + delta.height / canvas.height)))
        }
        var edited = draft
        if let index = cellIndex(id) {
            var cell = edited.cells[index]
            if activeTool == .photo, cell.photo != nil {
                var value = cell.transform
                value.zoom = min(8, max(0.1, value.zoom * Double(scale)))
                let delta = rotated(translation(CGFloat(value.zoom / cell.transform.zoom)), by: -cell.angle)
                let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: draft.gap * canvas.width / draft.canvasSize.width)
                value.angle = normalizedAngle(value.angle + rotation)
                value.offset.width += delta.width / frame.width
                value.offset.height += delta.height / frame.height
                cell.transform = boundedPhotoTransform(value, cell: cell)
            } else {
                var rect = CanvasEditing.scaledMaskRect(cell.rect, by: scale)
                let delta = translation(rect.width / cell.rect.width)
                rect.origin.x += delta.width / canvas.width
                rect.origin.y += delta.height / canvas.height
                cell.angle = normalizedAngle(cell.angle + rotation)
                cell.rect = CollageGeometry.boundedMaskRect(rect, shape: cell.shape, canvas: draft.canvasSize,
                                                            gap: draft.gap, angle: cell.angle)
                cell.transform = boundedPhotoTransform(cell.transform, cell: cell)
            }
            edited.cells[index] = cell
        } else if let index = edited.imageLayers.firstIndex(where: { $0.id == id }) {
            var layer = edited.imageLayers[index]
            let edge = max(layer.size.width, layer.size.height)
            let appliedScale = min(32768, max(16, edge * scale)) / edge
            layer.size.width *= appliedScale
            layer.size.height *= appliedScale
            layer.angle = normalizedAngle(layer.angle + rotation)
            layer.center = moved(layer.center, by: translation(appliedScale))
            edited.imageLayers[index] = layer
        } else if let index = edited.textLayers.firstIndex(where: { $0.id == id }) {
            var layer = edited.textLayers[index]
            let nextScale = min(16, max(0.1, layer.scale * Double(scale)))
            layer.center = moved(layer.center, by: translation(CGFloat(nextScale / layer.scale)))
            layer.scale = nextScale
            layer.angle = normalizedAngle(layer.angle + rotation)
            edited.textLayers[index] = layer
        } else { return }
        draft = edited
    }

    private func moveLayer(_ id: UUID, by delta: CGSize, canvas: CGSize) {
        func move(_ center: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, center.x + delta.width / canvas.width)),
                    y: min(1, max(0, center.y + delta.height / canvas.height)))
        }
        if let index = draft.imageLayers.firstIndex(where: { $0.id == id }) {
            draft.imageLayers[index].center = move(draft.imageLayers[index].center)
        } else if let index = draft.textLayers.firstIndex(where: { $0.id == id }) {
            draft.textLayers[index].center = move(draft.textLayers[index].center)
        }
    }

    private func scaleLayer(_ id: UUID, by factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        if let index = draft.imageLayers.firstIndex(where: { $0.id == id }) {
            let old = draft.imageLayers[index].size
            let edge = max(old.width, old.height)
            let multiplier = min(32768, max(16, edge * factor)) / max(1, edge)
            draft.imageLayers[index].size = CGSize(width: old.width * multiplier, height: old.height * multiplier)
        } else if let index = draft.textLayers.firstIndex(where: { $0.id == id }) {
            draft.textLayers[index].scale = min(16, max(0.1, draft.textLayers[index].scale * factor))
        }
    }

    private func rotateLayer(_ id: UUID, by delta: Double) {
        if let index = draft.imageLayers.firstIndex(where: { $0.id == id }) {
            draft.imageLayers[index].angle = normalizedAngle(draft.imageLayers[index].angle + delta)
        } else if let index = draft.textLayers.firstIndex(where: { $0.id == id }) {
            draft.textLayers[index].angle = normalizedAngle(draft.textLayers[index].angle + delta)
        }
    }

    private func rotated(_ offset: CGSize, by angle: Double) -> CGSize {
        let cosine = CGFloat(cos(angle)), sine = CGFloat(sin(angle))
        return CGSize(width: cosine * offset.width - sine * offset.height,
                      height: sine * offset.width + cosine * offset.height)
    }

    private func normalizedAngle(_ angle: Double) -> Double { atan2(sin(angle), cos(angle)) }

    private func canvasHandles(size: CGSize) -> some View {
        ZStack {
            ForEach(0..<4) { edge in
                Capsule().fill(Color.accentColor).frame(width: edge < 2 ? 12 : 44, height: edge < 2 ? 44 : 12)
                    .frame(width: 44, height: 44)
                    .overlay(EditorTouchSurface(shape: .rectangle, onBegin: {}, onUpdate: { update in
                        let dx = (update.current.x - update.previous.x) * draft.canvasSize.width / size.width
                        let dy = (update.current.y - update.previous.y) * draft.canvasSize.height / size.height
                        var inset = UIEdgeInsets.zero
                        switch edge { case 0: inset.left = -dx; case 1: inset.right = dx; case 2: inset.top = -dy; default: inset.bottom = dy }
                        resizeCanvas(inset)
                    }, onEnd: { _ in }))
                    .position(x: edge == 0 ? 0 : edge == 1 ? size.width : size.width / 2,
                              y: edge == 2 ? 0 : edge == 3 ? size.height : size.height / 2)
                    .accessibilityLabel(["左边界", "右边界", "上边界", "下边界"][edge])
                    .accessibilityIdentifier("canvas-edge-\(edge)")
            }
        }
    }

    private func resizeCanvas(_ insets: UIEdgeInsets) {
        CanvasEditing.resize(&document.draft, insets: insets)
        aspectRatio = .custom
    }

    private var toolDock: some View {
        HStack(spacing: 0) {
            ForEach(EditorInspector.allCases, id: \.self) { item in
                Button {
                    activeTool = item
                    if inspector == item { closeInspector(); return }
                    finishGesture()
                    navigatingCanvas = false; precise = false; inspector = item
                    switch item {
                    case .photo, .mask: backgroundEditing = false
                    case .background: backgroundEditing = draft.background.photo != nil
                    case .canvas: break
                    }
                } label: { toolLabel(item.rawValue, item.icon) }
                .foregroundStyle(activeTool == item ? Color.accentColor : .primary)
                .accessibilityIdentifier("tool-\(item.key)")
            }
            Button {
                closeInspector(); navigatingCanvas = false
                showingAdd = true
            } label: { toolLabel("添加", "plus") }
            .accessibilityIdentifier("tool-add")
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
                EmptyView() // The native reorderable List is hosted outside the inspector ScrollView.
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
                Text(backgroundEditing ? "背景照片" : selectedIndex.map { "蒙版 \($0 + 1)" } ?? "未选择蒙版")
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
                        Text("蒙版 \(index + 1)\(cell.photo == nil ? "（未填充）" : "")").tag(Optional(cell.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("mask-selection")
            }
            if let id = selectedID, !backgroundEditing {
                if cellIndex(id) != nil || draft.imageLayers.contains(where: { $0.id == id }) {
                    Button {
                        finishGesture()
                        pickerTarget = cellIndex(id) != nil ? .cell(id) : .image(id)
                    } label: { Label("选择照片", systemImage: "photo.on.rectangle") }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("mask-fill")
                } else if let layer = draft.textLayers.first(where: { $0.id == id }) {
                    Button("编辑文字") { textComposer = layer }
                        .accessibilityIdentifier("text-edit-inspector")
                }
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
            Button("旋转归零") { updateActive { $0.angle = 0 } }
                .accessibilityIdentifier("rotation-zero")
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
            Button(horizontal ? "水平归零" : "垂直归零") { binding.wrappedValue = 0 }
                .accessibilityIdentifier(horizontal ? "photo-x-zero" : "photo-y-zero")
        }
    }

    private var layersInspector: some View {
        List {
            Section("添加蒙版") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 65))], spacing: 10) {
                    ForEach(Array(MaskShape.presets.enumerated()), id: \.offset) { index, preset in
                        Button { addMask(shape: preset.shape) } label: {
                            VStack(spacing: 4) {
                                MaskOutline(shape: preset.shape).stroke(Color.accentColor, lineWidth: 2).frame(width: 30, height: 24)
                                Text(preset.name).font(.caption)
                            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("mask-add-\(index)")
                    }
                }
            }.moveDisabled(true).deleteDisabled(true)
            if let index = selectedIndex {
                Section("蒙版边框") { borderControls(index: index) }
                    .moveDisabled(true).deleteDisabled(true)
            }
            Section("图层（上面的行显示在最上层）") {
                ForEach(Array(draft.orderedLayerIDs.reversed()), id: \.self) { id in
                    HStack {
                        Button { selectedID = id; backgroundEditing = false } label: {
                            HStack {
                                Image(systemName: cellIndex(id) != nil ? "square.on.square" : draft.textLayers.contains(where: { $0.id == id }) ? "textformat" : "photo")
                                Text(layerTitle(id)).lineLimit(1)
                                Spacer()
                                if selectedID == id { Image(systemName: "checkmark.circle.fill") }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button(role: .destructive) { removeLayer(id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("删除\(layerTitle(id))")
                    }.accessibilityIdentifier("layer-row-\(id.uuidString)")
                }
                .onMove { source, destination in
                    var order = Array(draft.orderedLayerIDs.reversed())
                    order.move(fromOffsets: source, toOffset: destination)
                    draft.layerOrder = Array(order.reversed())
                }
            }
        }
        .listStyle(.plain)
        .environment(\.editMode, .constant(.active))
        .accessibilityIdentifier("layer-list")
    }

    private func layerTitle(_ id: UUID) -> String {
        if let index = cellIndex(id) { return "蒙版 \(index + 1)" }
        if let layer = draft.textLayers.first(where: { $0.id == id }) { return "文字：\(layer.text)" }
        return "图片"
    }

    private func borderControls(index: Int) -> some View {
        let colors: [(String, CanvasColor)] = [
            ("白", CanvasColor()), ("黑", CanvasColor(red: 0, green: 0, blue: 0)),
            ("米", CanvasColor(red: 0.96, green: 0.9, blue: 0.76)),
            ("红", CanvasColor(red: 0.9, green: 0.18, blue: 0.25)),
            ("蓝", CanvasColor(red: 0.15, green: 0.5, blue: 0.95))]
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("无") { draft.cells[index].border.width = 0 }
                    .accessibilityIdentifier("border-none")
                ForEach(colors.indices, id: \.self) { i in
                    Button {
                        draft.cells[index].border.color = colors[i].1
                        if draft.cells[index].border.width == 0 { draft.cells[index].border.width = max(2, draft.canvasSize.width * 0.008) }
                    } label: {
                        Circle().fill(colors[i].1.color).overlay(Circle().stroke(.gray)).frame(width: 26, height: 26)
                    }.accessibilityLabel("\(colors[i].0)色边框").accessibilityIdentifier("border-color-\(i)")
                }
            }.buttonStyle(.borderless)
            Slider(value: Binding(get: { Double(draft.cells[index].border.width) }, set: { draft.cells[index].border.width = $0 }),
                   in: 0...max(50, draft.canvasSize.width * 0.05))
                .accessibilityLabel("边框宽度").accessibilityIdentifier("border-width")
        }
    }

    private func removeLayer(_ id: UUID) {
        draft.cells.removeAll { $0.id == id }
        draft.imageLayers.removeAll { $0.id == id }
        draft.textLayers.removeAll { $0.id == id }
        draft.layerOrder.removeAll { $0 == id }
        if selectedID == id { selectedID = draft.orderedLayerIDs.last }
        swapFirstID = nil; swapping = false
    }

    private var canvasControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("画布").font(.headline)
            HStack {
                Button("四边扩大") {
                    resizeCanvas(UIEdgeInsets(top: draft.canvasSize.height * 0.05, left: draft.canvasSize.width * 0.05,
                                               bottom: draft.canvasSize.height * 0.05, right: draft.canvasSize.width * 0.05))
                }.accessibilityIdentifier("canvas-grow")
                Button("四边缩小") {
                    resizeCanvas(UIEdgeInsets(top: -draft.canvasSize.height * 0.05, left: -draft.canvasSize.width * 0.05,
                                               bottom: -draft.canvasSize.height * 0.05, right: -draft.canvasSize.width * 0.05))
                }.accessibilityIdentifier("canvas-shrink")
            }.buttonStyle(.bordered)
            TextField("作品名称", text: $document.draft.title)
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
                pickerTarget = .background
            } label: {
                Label(draft.background.photo == nil ? "选择背景照片" : "替换背景照片", systemImage: "photo")
            }
            .accessibilityIdentifier("background-photo")
            if draft.background.photo != nil {
                Button(backgroundEditing ? "返回蒙版照片编辑" : "调整背景照片") {
                    finishGesture()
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
            let difference = CGFloat(value.rounded()) - (horizontal ? draft.canvasSize.width : draft.canvasSize.height)
            resizeCanvas(horizontal ? UIEdgeInsets(top: 0, left: difference / 2, bottom: 0, right: difference / 2)
                                    : UIEdgeInsets(top: difference / 2, left: 0, bottom: difference / 2, right: 0))
        })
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
        if let id = swapFirstID, let index = cellIndex(id) {
            return "已选蒙版 \(index + 1)，选择另一张照片"
        }
        return "选择要交换的两张照片"
    }

    private func transform(for target: EditorPhotoTarget) -> PhotoTransform? {
        switch target {
        case .background: return draft.background.transform
        case .cell(let id): return cellIndex(id).map { draft.cells[$0].transform }
        case .image, .newImage: return nil
        }
    }

    private func boundedPhotoTransform(_ value: PhotoTransform, cell: CollageCell) -> PhotoTransform {
        guard let photo = cell.photo else { return value }
        let frame = CollageGeometry.frame(cell: cell, canvas: draft.canvasSize, gap: draft.gap)
        let visible = CGRect(x: -frame.minX, y: -frame.minY, width: draft.canvasSize.width, height: draft.canvasSize.height)
        return CollageGeometry.boundedTransform(value, source: photo.pixelSize, cell: frame.size,
                                                shape: cell.shape, visibleRect: visible, maskAngle: cell.angle)
    }

    private func setTransform(_ value: PhotoTransform, for target: EditorPhotoTarget) {
        guard value.zoom.isFinite, value.angle.isFinite,
              value.offset.width.isFinite, value.offset.height.isFinite else { return }
        switch target {
        case .background:
            guard let photo = draft.background.photo else { return }
            draft.background.transform = CollageGeometry.boundedTransform(value, source: photo.pixelSize, cell: draft.canvasSize)
        case .cell(let id):
            guard let index = cellIndex(id), draft.cells[index].photo != nil else { return }
            draft.cells[index].transform = boundedPhotoTransform(value, cell: draft.cells[index])
        case .image, .newImage: break
        }
    }

    private func setMaskRect(_ rect: CGRect, id: UUID) {
        guard let index = cellIndex(id) else { return }
        draft.cells[index].rect = CollageGeometry.boundedMaskRect(rect, shape: draft.cells[index].shape,
                                                                 canvas: draft.canvasSize, gap: draft.gap, angle: draft.cells[index].angle)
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
        legacyGestureActive = false
    }

    private func addMask(shape: MaskShape) {
        finishGesture()
        let offset = CGFloat(draft.cells.count % 4) * 0.04
        let cell = CollageCell(rect: CGRect(x: 0.15 + offset, y: 0.15 + offset, width: 0.6, height: 0.6), shape: shape)
        draft.layerOrder = draft.orderedLayerIDs + [cell.id]
        draft.cells.append(cell)
        selectedID = cell.id
        activeTool = .mask
        backgroundEditing = false
        swapping = false
        swapFirstID = nil
    }

    private func assignPhoto(_ photo: PhotoInput, to target: EditorPhotoTarget) {
        finishGesture()
        document.register([photo])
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
        case .image(let id):
            guard let index = draft.imageLayers.firstIndex(where: { $0.id == id }) else { return }
            draft.imageLayers[index].photo = photo
            draft.imageLayers[index].size.height = draft.imageLayers[index].size.width * photo.pixelSize.height / photo.pixelSize.width
            selectedID = id
        case .newImage:
            let scale = min(draft.canvasSize.width * 0.65 / photo.pixelSize.width, draft.canvasSize.height * 0.65 / photo.pixelSize.height)
            let layer = CollageImageLayer(photo: photo, size: CGSize(width: photo.pixelSize.width * scale, height: photo.pixelSize.height * scale))
            draft.layerOrder = draft.orderedLayerIDs + [layer.id]
            draft.imageLayers.append(layer)
            selectedID = layer.id
        }
        if case .cell = target { activeTool = .photo }
        backgroundEditing = target == .background
        swapping = false
        swapFirstID = nil
        if let value = transform(for: target) { setTransform(value, for: target) }
    }

    private func performPendingAdd() {
        let action = pendingAdd
        pendingAdd = nil
        backgroundEditing = false
        activeTool = .mask
        switch action {
        case .text: textComposer = CollageTextLayer(fontSize: min(512, draft.canvasSize.width * 0.07))
        case .image: pickerTarget = .newImage
        case nil: break
        }
    }

    private func loadPendingSelection() {
        guard let (target, results) = pendingSelection else { return }
        pendingSelection = nil
        guard !results.isEmpty else { return }
        selectionLoader.load(results, count: 1) { result in
            switch result {
            case .success(let photos):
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

private enum EditorAddAction { case text, image }

private enum EditorPhotoTarget: Hashable, Identifiable {
    case cell(UUID), image(UUID), background, newImage
    var id: Self { self }
}

private struct CanvasBackgroundView: UIViewRepresentable {
    let color: UIColor

    func makeUIView(context: Context) -> CanvasBackgroundSurface {
        let view = CanvasBackgroundSurface()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = true
        view.accessibilityTraits = .image
        view.accessibilityLabel = "画布"
        view.accessibilityIdentifier = "editor-canvas-frame"
        return view
    }

    func updateUIView(_ view: CanvasBackgroundSurface, context: Context) {
        view.backgroundColor = color
    }
}

private final class CanvasBackgroundSurface: UIView {
    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds, in: self) }
        set { super.accessibilityFrame = newValue }
    }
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


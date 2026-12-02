import SwiftUI
import UIKit
import Photos
import ImageIO

@MainActor
private final class ExportModel: ObservableObject {
    enum Prompt: Identifiable {
        case deleteIntent, deleteSubset, notice(String)
        var id: String {
            switch self {
            case .deleteIntent: return "intent"
            case .deleteSubset: return "subset"
            case .notice(let text): return text
            }
        }
    }

    @Published var result: ExportResult?
    @Published var generating = false
    @Published var busy = false
    @Published var saved = false
    @Published var deleted = false
    @Published var error: String?
    @Published var prompt: Prompt?
    @Published var selectedQuality = 1
    private var generation: Task<Void, Never>?
    private var ownedDirectory: URL?
    private(set) var deletionAssets: [PHAsset] = []

    deinit {
        generation?.cancel()
        if let ownedDirectory { try? FileManager.default.removeItem(at: ownedDirectory) }
    }

    func cancelRender() {
        generation?.cancel()
        generation = nil
        generating = false
    }

    func generate(draft: CollageDraft, metadata: MetadataChoice) {
        cancelRender()
        if let old = result { try? FileManager.default.removeItem(at: old.directory) }
        ownedDirectory = nil
        result = nil
        saved = false
        deleted = false
        error = nil
        generating = true
        generation = Task { [weak self] in
            do {
                let output = try await CollageExporter.render(draft: draft, metadata: metadata)
                guard !Task.isCancelled, let self else {
                    try? FileManager.default.removeItem(at: output.directory)
                    return
                }
                self.ownedDirectory = output.directory
                self.result = output
                self.selectedQuality = 1
                self.generating = false
                self.generation = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.error = error.localizedDescription
                self.generating = false
                self.generation = nil
            }
        }
    }

    func save(askDelete: Bool) {
        guard !busy, !generating, let result,
              let candidate = result.candidates.first(where: { $0.id == selectedQuality }) else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await PhotosService.save(url: candidate.url)
                saved = true
                if askDelete && !deleted { prompt = .deleteIntent }
            } catch {
                // Keep the exact candidate files and zoom preview for a retry.
                self.error = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    func findDeletionCandidates(draft: CollageDraft) {
        guard saved, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                deletionAssets = try await PhotosService.deletionCandidates(photos: draft.usedPhotos)
                prompt = deletionAssets.isEmpty
                    ? .notice("没有可删除的原图。系统未提供标识或未允许访问；已保存的拼图不受影响。")
                    : .deleteSubset
            } catch {
                prompt = .notice("无法读取本次原图：\(error.localizedDescription)。已保存的拼图不受影响。")
            }
        }
    }

    func deleteOriginals() {
        guard saved, !busy, !deletionAssets.isEmpty else { return }
        busy = true
        let assets = deletionAssets
        deletionAssets = []
        Task {
            defer { busy = false }
            do {
                try await PhotosService.delete(assets: assets)
                deleted = true
                prompt = .notice("原图已删除，拼图已保留。")
            } catch {
                prompt = .notice("未删除原图：\(error.localizedDescription)。已保存的拼图不受影响。")
            }
        }
    }
}

struct ExportView: View {
    let draft: CollageDraft
    @Binding var metadata: MetadataChoice
    @Environment(\.presentationMode) private var presentationMode
    @StateObject private var model = ExportModel()
    @AppStorage(Preferences.askDelete) private var askDelete = true
    @AppStorage(Preferences.askMetadata) private var askMetadata = true
    @State private var showingMetadata = false
    @State private var metadataCommitted = false
    @State private var started = false

    var body: some View {
        GeometryReader { viewport in
        ScrollView {
        VStack(spacing: 12) {
            if let result = model.result {
                Text("\(Int(result.pixelSize.width)) × \(Int(result.pixelSize.height)) 像素")
                    .font(.headline).accessibilityIdentifier("export-dimensions")
                if result.downscaled {
                    Text("请求画布 \(Int(draft.canvasSize.width)) × \(Int(draft.canvasSize.height))；为控制内存，导出长边等比缩至 4096 像素。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("JPEG 档位", selection: $model.selectedQuality) {
                    ForEach(result.candidates) { candidate in
                        Text(candidate.name).tag(candidate.id)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("export-quality")
                HStack(alignment: .top, spacing: 8) {
                    ForEach(result.candidates) { candidate in
                        VStack(spacing: 2) {
                            Text(candidate.name).fontWeight(candidate.id == model.selectedQuality ? .bold : .regular)
                            Text(ByteCountFormatter.string(fromByteCount: candidate.bytes, countStyle: .file))
                            Text("\(candidate.bytes) 字节")
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("export-candidate-\(candidate.id)")
                    }
                }
                if let candidate = result.candidates.first(where: { $0.id == model.selectedQuality }) {
                    Text("\(ByteCountFormatter.string(fromByteCount: candidate.bytes, countStyle: .file))（\(candidate.bytes) 字节）")
                        .font(.subheadline).accessibilityIdentifier("export-bytes")
                    JPEGZoomView(url: candidate.url)
                        .frame(height: max(240, viewport.size.height - 430))
                        .accessibilityIdentifier("export-preview")
                    Text("双指缩放、拖动查看实际 JPEG；三档构图与像素尺寸相同。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if model.generating || !started {
                Spacer()
                ProgressView("正在生成三档 JPEG…")
                Spacer()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                    Text("尚无预览").font(.headline)
                    Text("请生成 JPEG 后保存。").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red).font(.callout)
                    .accessibilityIdentifier("export-error")
                if model.result == nil {
                    Button("重新生成") { model.generate(draft: draft, metadata: metadata) }
                        .disabled(model.generating || model.busy)
                }
            }
            if model.saved {
                Label("拼图已保存到相册", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).accessibilityIdentifier("export-saved")
                if !model.deleted {
                    Button(role: .destructive) { model.prompt = .deleteIntent } label: {
                        Text("删除本次原图").frame(maxWidth: .infinity)
                    }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.large)
                        .accessibilityIdentifier("delete-originals")
                        .disabled(model.busy)
                }
            }
            Button {
                model.save(askDelete: askDelete)
            } label: {
                HStack {
                    if model.busy { ProgressView() }
                    Text(model.saved ? "再次保存当前档位" : "保存当前档位到相册")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.result == nil || model.generating || model.busy)
            .accessibilityIdentifier("export-save")
        }
        .padding()
        }
        }
        .navigationTitle("预览与保存")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if askMetadata {
                Button("照片信息") {
                    metadataCommitted = false
                    showingMetadata = true
                }
                    .disabled(model.busy || model.generating)
                    .accessibilityIdentifier("export-metadata")
            }
        }
        .task {
            guard !started else { return }
            started = true
            model.generate(draft: draft, metadata: metadata)
        }
        .onDisappear { model.cancelRender() }
        .sheet(isPresented: $showingMetadata, onDismiss: {
            if metadataCommitted {
                model.generate(draft: draft, metadata: metadata)
            } else {
                presentationMode.wrappedValue.dismiss()
            }
        }) {
            MetadataSelectionView(draft: draft, choice: metadata) { choice in
                metadata = choice
                metadataCommitted = true
                showingMetadata = false
            }
        }
        .alert(item: $model.prompt) { prompt in
            switch prompt {
            case .deleteIntent:
                return Alert(title: Text("是否删除本次原图？"),
                             message: Text("默认保留。只有继续才会请求访问原图；删除还需系统确认。"),
                             primaryButton: .destructive(Text("查看可删除原图")) { model.findDeletionCandidates(draft: draft) },
                             secondaryButton: .cancel(Text("保留原图")))
            case .deleteSubset:
                return Alert(title: Text("确认删除可访问的原图？"),
                             message: Text("本次实际使用的 \(draft.usedPhotos.count) 张照片中，可删除 \(model.deletionAssets.count) 张（重复标识已合并）。仅删除此子集，其余原图保留。系统将再次确认。"),
                             primaryButton: .destructive(Text("删除这 \(model.deletionAssets.count) 张")) { model.deleteOriginals() },
                             secondaryButton: .cancel(Text("保留原图")))
            case .notice(let text):
                return Alert(title: Text("原图处理"), message: Text(text), dismissButton: .default(Text("好")))
            }
        }
    }
}

struct MetadataSelectionView: View {
    let draft: CollageDraft
    let completion: (MetadataChoice) -> Void
    @State private var choice: MetadataChoice

    init(draft: CollageDraft, choice: MetadataChoice, completion: @escaping (MetadataChoice) -> Void) {
        self.draft = draft
        self.completion = completion
        _choice = State(initialValue: choice)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Text("默认不写入照片信息。拍摄时间与 GPS 可分别选择不同照片；每列最多选一项。不会复制设备标识，也不会拼接多个位置。")
                }
                Section("全部来源照片") {
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top, spacing: 8) {
                                Text("照片").frame(width: 60, alignment: .leading)
                                Text("拍摄时间").frame(width: 112, alignment: .leading)
                                Text("GPS 位置").frame(width: 112, alignment: .leading)
                            }.font(.headline)
                            HStack(alignment: .top, spacing: 8) {
                                Text("不写入").frame(width: 60, alignment: .leading)
                                radio("不写入时间", selected: choice.dateSourceID == nil) { choice.dateSourceID = nil }
                                    .accessibilityIdentifier("metadata-date-none")
                                radio("不写入 GPS", selected: choice.gpsSourceID == nil) { choice.gpsSourceID = nil }
                                    .accessibilityIdentifier("metadata-gps-none")
                            }
                            Divider()
                            ForEach(Array(draft.metadataPhotos.enumerated()), id: \.element.id) { index, photo in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Image(uiImage: photo.thumbnail).resizable().scaledToFit()
                                            .frame(width: 52, height: 52)
                                        Text("照片 \(index + 1)")
                                            .font(.caption)
                                    }.frame(width: 60, alignment: .leading)
                                    radio(photo.captureDate ?? "拍摄时间不可用", selected: choice.dateSourceID == photo.id) {
                                        choice.dateSourceID = photo.id
                                    }
                                    .disabled(photo.captureDate == nil)
                                    .accessibilityLabel("照片 \(index + 1) 拍摄时间：\(photo.captureDate ?? "不可用")")
                                    .accessibilityIdentifier("metadata-date-\(index)")
                                    radio(gpsDescription(photo), selected: choice.gpsSourceID == photo.id) {
                                        choice.gpsSourceID = photo.id
                                    }
                                    .disabled(!hasGPS(photo))
                                    .accessibilityLabel("照片 \(index + 1) GPS：\(gpsDescription(photo))")
                                    .accessibilityIdentifier("metadata-gps-\(index)")
                                }
                                Divider()
                            }
                        }.padding(.vertical, 4)
                    }
                    Text("信息只能从已选文件读取；不可用时不会申请全库访问权限。")
                        .font(.caption)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    completion(choice)
                } label: {
                    Text("完成").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("metadata-done")
                .padding()
                .background(Color(uiColor: .systemGroupedBackground))
            }
            .navigationTitle("是否写入照片信息？")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
    }

    private func radio(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: selected ? "largecircle.fill.circle" : "circle")
                .font(.caption)
                .frame(width: 112, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func hasGPS(_ photo: PhotoInput) -> Bool {
        guard let gps = photo.gps else { return false }
        return gps[kCGImagePropertyGPSLatitude as String] != nil
            && gps[kCGImagePropertyGPSLongitude as String] != nil
    }

    private func gpsDescription(_ photo: PhotoInput) -> String {
        guard let gps = photo.gps,
              let latitude = gps[kCGImagePropertyGPSLatitude as String],
              let longitude = gps[kCGImagePropertyGPSLongitude as String] else { return "系统未交付可用 GPS 位置" }
        let latitudeRef = gps[kCGImagePropertyGPSLatitudeRef as String] as? String ?? ""
        let longitudeRef = gps[kCGImagePropertyGPSLongitudeRef as String] as? String ?? ""
        return "纬度 \(latitude)° \(latitudeRef)，经度 \(longitude)° \(longitudeRef)"
    }
}

private struct JPEGZoomView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> JPEGScrollView { JPEGScrollView() }
    func updateUIView(_ view: JPEGScrollView, context: Context) { view.load(url: url) }
}

private final class JPEGScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var loadedURL: URL?
    private var previousBounds = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .secondarySystemBackground
        showsVerticalScrollIndicator = true
        showsHorizontalScrollIndicator = true
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityIdentifier = "export-preview"
        accessibilityLabel = "实际 JPEG 预览，可双指缩放和拖动"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func load(url: URL) {
        guard url != loadedURL else { return }
        loadedURL = url
        let previousSize = imageView.image?.size
        imageView.image = UIImage(contentsOfFile: url.path)
        guard let image = imageView.image else { return }
        if image.size != previousSize {
            zoomScale = 1
            imageView.frame = CGRect(origin: .zero, size: image.size)
            contentSize = image.size
            previousBounds = .zero
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
        if previousBounds != bounds.size {
            previousBounds = bounds.size
            minimumZoomScale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            maximumZoomScale = max(4, minimumZoomScale * 8)
            zoomScale = minimumZoomScale
        }
        centerImage()
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
    private func centerImage() {
        let horizontal = max(0, (bounds.width - imageView.frame.width) / 2)
        let vertical = max(0, (bounds.height - imageView.frame.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        accessibilityValue = String(format: "%.3f", zoomScale)
    }
}

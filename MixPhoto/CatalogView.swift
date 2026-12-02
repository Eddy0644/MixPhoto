import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

struct CatalogView: View {
    @StateObject private var store = TemplateStore()
    @StateObject private var selectionLoader = PhotoSelectionLoader()
    @State private var count = 2
    @State private var pickerTemplate: CollageTemplate?
    @State private var draft: CollageDraft?
    @State private var showEditor = false
    @State private var showImports = false
    @State private var showSettings = false
    @State private var showDrafts = false
    @State private var pendingDraft: CollageDraft?
    @State private var pendingSelection: (CollageTemplate, [PHPickerResult])?
    @State private var error: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("选择模板后按原图尺寸自动排版，进入编辑器仍可自由调整。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Picker("照片数量", selection: $count) {
                        ForEach(2...6, id: \.self) { Text("\($0) 张").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("template-count")
                    Button {
                        draft = AdaptiveLayout.custom(count: count)
                        showEditor = true
                    } label: {
                        Label("自定义 · \(count) 张：从空白画布开始", systemImage: "plus.rectangle.on.rectangle")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("custom-canvas")
                    if let message = store.loadError {
                        Text(message).font(.footnote).foregroundStyle(.red)
                    }
                    let entries = store.catalog.filter { $0.template.cells.count == count }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 14)], spacing: 14) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            Button {
                                draft = nil
                                pendingSelection = nil
                                pickerTemplate = entry.template
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    TemplateThumbnail(template: entry.template)
                                        .frame(height: 125)
                                    Text(entry.template.name).font(.headline).lineLimit(2)
                                    Text(entry.sourceName).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(.background, in: RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(entry.template.name)，\(count) 张照片，\(entry.sourceName)")
                            .accessibilityIdentifier("template-\(index)")
                        }
                    }
                }.padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("MixPhoto")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showImports = true } label: {
                        Label("导入", systemImage: "square.and.arrow.down")
                    }
                        .accessibilityIdentifier("catalog-import")
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showDrafts = true } label: {
                        Label("草稿", systemImage: "doc.on.doc")
                    }
                        .accessibilityIdentifier("drafts-open")
                    Button { showSettings = true } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                        .accessibilityIdentifier("settings-open")
                }
            }
            .sheet(item: $pickerTemplate, onDismiss: loadPendingSelection) { template in
                PhotoPicker(count: template.cells.count) { results in
                    pendingSelection = (template, results)
                    // Close the system picker before showing any app progress or error UI.
                    pickerTemplate = nil
                }
            }
            .sheet(isPresented: $showImports) { TemplateImportView(store: store) }
            .sheet(isPresented: $showSettings) { MixPhotoSettingsView() }
            .sheet(isPresented: $showDrafts, onDismiss: openPendingDraft) {
                DraftLibraryView { restored in
                    pendingDraft = restored
                    showDrafts = false
                }
            }
            .background {
                NavigationLink(isActive: $showEditor) {
                    if let draft { EditorView(draft: draft) }
                } label: { EmptyView() }
                    .hidden()
            }
            .onChange(of: showEditor) { visible in if !visible { draft = nil } }
            .alert("无法选择照片", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
        .navigationViewStyle(.stack)
        .disabled(selectionLoader.isLoading)
        .accessibilityHidden(selectionLoader.isLoading)
        .overlay {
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
        .onDisappear { selectionLoader.cancel() }
    }

    private func openPendingDraft() {
        guard let restored = pendingDraft else { return }
        pendingDraft = nil
        draft = restored
        showEditor = true
    }

    private func loadPendingSelection() {
        guard let (template, results) = pendingSelection else { return }
        pendingSelection = nil
        guard !results.isEmpty else { return }
        selectionLoader.load(results, count: template.cells.count) { result in
            switch result {
            case .success(let photos):
                draft = AdaptiveLayout.makeDraft(template: template, photos: photos)
                showEditor = true
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }
}

private struct DraftLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var summaries: [DraftSummary]?
    @State private var listError: String?
    @State private var operation: String?
    @State private var operationError: String?
    @State private var deletion: DraftSummary?
    let onOpen: (CollageDraft) -> Void

    var body: some View {
        NavigationView {
            Group {
                if let operation {
                    ProgressView(operation)
                } else if let listError {
                    Text("无法读取草稿列表：\(listError)")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                } else if let summaries {
                    if summaries.isEmpty {
                        Text("尚无已保存的草稿").foregroundStyle(.secondary)
                            .accessibilityIdentifier("drafts-empty")
                    } else {
                        List(summaries) { summary in
                            Button {
                                perform("正在打开草稿…", failure: "无法打开草稿") {
                                    onOpen(try await DraftStore.shared.load(summary.id))
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(summary.title).font(.headline)
                                    Text(summary.updatedAt, format: .dateTime.year().month().day().hour().minute())
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("draft-row-\(summary.id.uuidString)")
                            .swipeActions(allowsFullSwipe: false) {
                                Button { deletion = summary } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                            .accessibilityAction(named: Text("删除草稿")) { deletion = summary }
                        }
                    }
                } else {
                    ProgressView("正在读取草稿…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("草稿")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(operation != nil)
                        .accessibilityIdentifier("drafts-done")
                }
            }
            .alert("删除草稿？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                   presenting: deletion) { summary in
                Button("删除", role: .destructive) {
                    perform("正在删除草稿…", failure: "无法删除草稿") {
                        try await DraftStore.shared.delete(summary.id)
                        summaries?.removeAll { $0.id == summary.id }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { summary in
                Text("“\(summary.title)”的草稿将从本机删除，不会删除相册中的照片。")
            }
            .alert("草稿操作失败", isPresented: Binding(get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
                Button("好", role: .cancel) { operationError = nil }
            } message: { Text(operationError ?? "") }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(operation != nil)
        .task {
            do {
                let saved = try await DraftStore.shared.list()
                if !Task.isCancelled { summaries = saved }
            } catch {
                if !Task.isCancelled { listError = error.localizedDescription }
            }
        }
    }

    private func perform(_ message: String, failure: String, action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        operation = message
        Task { @MainActor in
            defer { operation = nil }
            do { try await action() }
            catch { operationError = "\(failure)：\(error.localizedDescription)" }
        }
    }
}

private struct TemplateThumbnail: View {
    let template: CollageTemplate
    private let colors: [Color] = [.blue, .orange, .mint, .purple, .pink, .teal]

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, geometry.size.height * CGFloat(template.ratio))
            let height = width / CGFloat(template.ratio)
            ZStack(alignment: .topLeading) {
                Color.white
                ForEach(Array(template.cells.enumerated()), id: \.offset) { index, cell in
                    MaskOutline(shape: template.shapes?[index] ?? .rectangle)
                        .fill(LinearGradient(colors: [colors[index % colors.count], colors[index % colors.count].opacity(0.75)], startPoint: .top, endPoint: .bottom))
                        .overlay(MaskOutline(shape: template.shapes?[index] ?? .rectangle).stroke(.white, lineWidth: 2))
                        .frame(width: width * CGFloat(cell[2]), height: height * CGFloat(cell[3]))
                        .offset(x: width * CGFloat(cell[0]), y: height * CGFloat(cell[1]))
                }
            }
            .frame(width: width, height: height)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityHidden(true)
    }
}

private struct MixPhotoSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Preferences.askDelete) private var askDelete = true
    @AppStorage(Preferences.askMetadata) private var askMetadata = true
    @AppStorage(Preferences.autoSaveDraft) private var autoSaveDraft = false

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Toggle("保存后询问删除原图", isOn: $askDelete)
                        .accessibilityIdentifier("settings-ask-delete")
                } footer: {
                    Text("默认保留原图。关闭后只跳过询问，绝不会自动删除；保存成功后仍可主动删除本次原图。")
                }
                Section {
                    Toggle("导出时询问照片信息", isOn: $askMetadata)
                        .accessibilityIdentifier("settings-ask-metadata")
                } footer: {
                    Text("关闭代表不写入照片信息。开启后仍默认不写；只有明确选择某一张源图的拍摄时间或位置才会写入。不会申请定位权限。")
                }
                Section {
                    Toggle("自动保存草稿", isOn: $autoSaveDraft)
                        .accessibilityIdentifier("settings-autosave-draft")
                } footer: {
                    Text("默认关闭，可以在编辑器中手动保存。开启后会把编辑和所需原图保存到本机，可从首页的草稿列表继续编辑。")
                }
                Section("隐私") {
                    Text("选照片使用系统选择器。模板订阅只下载布局 JSON，不上传照片，不使用 Cookie；保存与删除分别请求相册权限。")
                }
            }
            .navigationTitle("设置")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.accessibilityIdentifier("settings-done") } }
        }
        .navigationViewStyle(.stack)
    }
}

private struct TemplateImportView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TemplateStore
    @State private var text = ""
    @State private var subscriptionURL = ""
    @State private var showFile = false
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?
    @State private var replacement: CollageTemplate?

    var body: some View {
        NavigationView {
            Form {
                if busy {
                    Section { ProgressView("正在读取与验证…").accessibilityIdentifier("import-loading") }
                }
                if let status { Section { Text(status).foregroundStyle(.green).accessibilityIdentifier("import-status") } }
                if let loadError = store.loadError { Section { Text(loadError).foregroundStyle(.red) } }
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 140)
                        .font(.system(.footnote, design: .monospaced))
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("单模板 JSON")
                        .accessibilityIdentifier("import-json")
                    Button("导入粘贴的模板") { importText() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("import-text")
                    Button { showFile = true } label: {
                        Label("从 JSON 文件导入", systemImage: "doc")
                    }
                        .accessibilityIdentifier("import-file")
                } header: { Text("单模板 · 最大 1 MiB") } footer: { Text("同一来源的相同 id 会先询问是否替换；取消不会修改模板。") }
                Section("完整示例") {
                    Text(TemplateLibrary.example).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = TemplateLibrary.example
                        status = "示例已复制。"
                    } label: {
                        Label("复制示例", systemImage: "doc.on.doc")
                    }.accessibilityIdentifier("import-copy-example")
                    Text("cells 使用左上原点的 [x,y,width,height]，范围 0–1；允许留白，不允许内部重叠，2–6 格。aspect 为宽和高。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    TextField("https://example.com/templates.json", text: $subscriptionURL)
                        .keyboardType(.URL).textContentType(.URL)
                        .disableAutocorrection(true).textInputAutocapitalization(.never)
                        .accessibilityIdentifier("subscription-url")
                    Button("添加或更新订阅") {
                        runNetwork {
                            try await store.subscribe(subscriptionURL)
                            status = "订阅已验证并保存。"
                        }
                    }
                    .disabled(subscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("subscription-add")
                } header: { Text("HTTPS 订阅") } footer: {
                    Text("格式：{\"version\":1,\"templates\":[单模板,…]}。每次最多 1 MiB、1–256 项；任一项无效整批拒绝，失败保留旧缓存。重定向也必须是 HTTPS。")
                }
                ForEach(store.sources) { source in
                    Section(source.title) {
                        if let url = source.url {
                            Text(url.absoluteString).font(.caption).textSelection(.enabled)
                            Button {
                                runNetwork {
                                    try await store.refresh(id: source.id)
                                    status = "订阅已刷新。"
                                }
                            } label: {
                                Label("刷新订阅", systemImage: "arrow.clockwise")
                            }.accessibilityIdentifier("subscription-refresh-\(source.id)")
                        }
                        Text("\(source.templates.count) 个模板").foregroundStyle(.secondary)
                        Button(source.url == nil ? "移除本地导入的模板" : "移除此订阅", role: .destructive) {
                            perform { try store.removeSource(id: source.id); status = "来源已移除；其他来源不受影响。" }
                        }.accessibilityIdentifier("source-remove-\(source.id)")
                    }
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle("模板导入与订阅")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(busy).accessibilityIdentifier("import-done") } }
            .fileImporter(isPresented: $showFile, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    importFile(url)
                case .failure(let failure):
                    if (failure as NSError).code != NSUserCancelledError { error = failure.localizedDescription }
                }
            }
            .confirmationDialog("替换同 id 的本地模板？", isPresented: Binding(get: { replacement != nil }, set: { if !$0 { replacement = nil } }), titleVisibility: .visible) {
                if let template = replacement {
                    Button("替换「\(template.name)」", role: .destructive) {
                        perform { try store.importTemplate(template, replacing: true); status = "模板已替换。" }
                        replacement = nil
                    }
                }
                Button("取消", role: .cancel) { replacement = nil }
            } message: { Text("只替换本地来源的同 id 模板，不修改订阅、内置模板或正在编辑的拼图。") }
            .alert("操作失败，原有模板未改变", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
        .navigationViewStyle(.stack)
    }

    private func prepare(_ template: CollageTemplate) throws {
        if store.importedTemplate(id: template.id) != nil { replacement = template }
        else { try store.importTemplate(template); status = "已导入「\(template.name)」。切换到 \(template.cells.count) 张查看。" }
    }

    private func perform(_ action: () throws -> Void) {
        status = nil
        do { try action() }
        catch { self.error = error.localizedDescription }
    }

    private func importFile(_ url: URL) {
        busy = true
        status = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let template = try await Task.detached(priority: .userInitiated) {
                    try TemplateLibrary.decodeTemplate(TemplateLibrary.readFile(url))
                }.value
                try prepare(template)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func importText() {
        busy = true
        status = nil
        let input = text
        Task { @MainActor in
            defer { busy = false }
            do {
                let template = try await Task.detached(priority: .userInitiated) {
                    guard input.utf8.count <= TemplateLibrary.maximumBytes else { throw MixError("JSON 不能超过 1 MiB。") }
                    return try TemplateLibrary.decodeTemplate(Data(input.utf8))
                }.value
                try prepare(template)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func runNetwork(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        status = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}

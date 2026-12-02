import SwiftUI

/// Owns temporary inputs until both the editor and any in-flight disk save finish.
@MainActor
final class EditorDocument: ObservableObject {
    @Published var draft: CollageDraft {
        didSet {
            revision += 1
            if autoSave { scheduleSave() }
        }
    }
    @Published private(set) var status = ""
    private var sources = Set<URL>()
    private var autoSave = false
    private var revision = 0
    private var savedRevision = -1
    private var debounce: Task<Void, Never>?

    init(draft: CollageDraft) {
        self.draft = draft
        register(draft.metadataPhotos + draft.usedPhotos)
    }

    func register(_ photos: [PhotoInput]) { sources.formUnion(photos.map(\.url)) }

    func setAutoSave(_ enabled: Bool) {
        autoSave = enabled
        debounce?.cancel()
        debounce = nil
        if enabled { scheduleSave() }
    }

    private func scheduleSave() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_200_000_000) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.debounce = nil
            self.save()
        }
    }

    func flushAutoSave() {
        if autoSave && savedRevision != revision { save() }
    }

    func save() {
        debounce?.cancel()
        debounce = nil
        let snapshot = draft
        let savingRevision = revision
        status = "正在保存草稿…"
        Task { [self] in
            do {
                try await DraftStore.shared.save(snapshot)
                savedRevision = max(savedRevision, savingRevision)
                if revision == savingRevision { status = "草稿已保存" }
            } catch {
                status = "草稿保存失败：\(error.localizedDescription)"
            }
        }
    }

    deinit {
        debounce?.cancel()
        for url in sources where url.isFileURL { try? FileManager.default.removeItem(at: url) }
    }
}

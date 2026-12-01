import Foundation
import Combine

enum TemplateLibrary {
    static let maximumBytes = 1_048_576
    static let example = """
    {"version":1,"id":"duo","name":"双列","aspect":[4,3],"cells":[[0,0,0.5,1],[0.5,0,0.5,1]]}
    """

    static func validate(_ template: CollageTemplate) throws {
        let label = template.name.isEmpty ? template.id : template.name
        func invalid(_ reason: String) -> MixError { MixError("模板「\(label)」：\(reason)") }
        guard template.version == 1 else { throw invalid("只支持 version 1。") }
        guard !template.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !template.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalid("id 和 name 不能为空。")
        }
        guard template.aspect.count == 2, template.aspect.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw invalid("aspect 必须包含两个有限正数。")
        }
        let ratio = template.aspect[0] / template.aspect[1]
        guard ratio.isFinite, (0.25...4).contains(ratio) else { throw invalid("比例必须介于 1:4 和 4:1。") }
        guard (2...6).contains(template.cells.count) else { throw invalid("必须包含 2–6 个格子。") }
        // Only absorb floating-point arithmetic noise, not visible gaps or intersections.
        let epsilon = 1e-12
        for (index, cell) in template.cells.enumerated() {
            guard cell.count == 4, cell.allSatisfy(\.isFinite) else {
                throw invalid("第 \(index + 1) 格必须是四个有限数值 [x,y,width,height]。")
            }
            guard cell[0] >= 0, cell[1] >= 0, cell[2] > 0, cell[3] > 0,
                  cell[0] + cell[2] <= 1 + epsilon, cell[1] + cell[3] <= 1 + epsilon else {
                throw invalid("第 \(index + 1) 格为空或超出画布。")
            }
            for previous in template.cells.prefix(index) {
                let width = min(cell[0] + cell[2], previous[0] + previous[2]) - max(cell[0], previous[0])
                let height = min(cell[1] + cell[3], previous[1] + previous[3]) - max(cell[1], previous[1])
                if width > epsilon && height > epsilon { throw invalid("第 \(index + 1) 格与其他格子内部重叠。") }
            }
        }
    }

    static func decodeTemplate(_ data: Data) throws -> CollageTemplate {
        try checkSize(data)
        let template: CollageTemplate
        do { template = try JSONDecoder().decode(CollageTemplate.self, from: data) }
        catch { throw MixError("模板 JSON 格式错误：\(decodingIssue(error))") }
        try validate(template)
        return template
    }

    private struct SubscriptionDocument: Decodable {
        let version: Int
        let templates: [CollageTemplate]
    }

    static func decodeSubscription(_ data: Data) throws -> [CollageTemplate] {
        try checkSize(data)
        let document: SubscriptionDocument
        do { document = try JSONDecoder().decode(SubscriptionDocument.self, from: data) }
        catch { throw MixError("订阅 JSON 格式错误：\(decodingIssue(error))") }
        guard document.version == 1 else { throw MixError("订阅只支持 version 1。") }
        guard (1...256).contains(document.templates.count) else { throw MixError("订阅必须包含 1–256 个模板。") }
        var ids = Set<String>()
        for template in document.templates {
            try validate(template)
            guard ids.insert(template.id).inserted else { throw MixError("订阅内模板 id「\(template.id)」重复；整批未导入。") }
        }
        return document.templates
    }

    private static func checkSize(_ data: Data) throws {
        guard data.count <= maximumBytes else { throw MixError("JSON 不能超过 1 MiB。") }
    }

    private static func decodingIssue(_ error: Error) -> String {
        let context: DecodingError.Context
        let missingKey: String?
        switch error {
        case DecodingError.keyNotFound(let key, let value): context = value; missingKey = key.stringValue
        case DecodingError.typeMismatch(_, let value), DecodingError.valueNotFound(_, let value), DecodingError.dataCorrupted(let value):
            context = value; missingKey = nil
        default: return error.localizedDescription
        }
        let path = context.codingPath.map { key in key.intValue.map { "[\($0)]" } ?? key.stringValue }.joined(separator: ".")
        let location = path.isEmpty ? "根对象" : path
        if let missingKey { return "\(location) 缺少字段 \(missingKey)。" }
        return "\(location)：\(context.debugDescription)"
    }

    static func readFile(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var result = Data()
        while result.count <= maximumBytes {
            let chunk = try file.read(upToCount: min(65_536, maximumBytes + 1 - result.count)) ?? Data()
            if chunk.isEmpty { break }
            result.append(chunk)
        }
        try checkSize(result)
        return result
    }

    static func subscriptionURL(_ text: String) throws -> URL {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, let url = parts.url else {
            throw MixError("订阅地址必须是没有用户名和密码的 HTTPS URL。")
        }
        return url
    }

    static func layoutKey(_ cells: [[Double]]) -> String {
        cells.map { cell in cell.map { String(Int64(($0 * 1_000_000_000).rounded())) }.joined(separator: ",") }
            .sorted().joined(separator: ";")
    }

    static let builtins: [CollageTemplate] = {
        var templates: [CollageTemplate] = []
        for count in 2...6 {
            var layouts: [String: ([[Double]], [Double])] = [:]
            func add(_ cells: [[Double]], aspect: [Double] = [4, 3]) {
                let key = layoutKey(cells)
                if layouts[key] == nil { layouts[key] = (cells, aspect) }
            }
            func transpose(_ cells: [[Double]]) -> [[Double]] { cells.map { [$0[1], $0[0], $0[3], $0[2]] } }
            func compositions(_ remaining: Int, _ rows: [Int]) {
                if remaining == 0 {
                    let height = 1 / Double(rows.count)
                    var cells: [[Double]] = []
                    for (row, columns) in rows.enumerated() {
                        for column in 0..<columns {
                            cells.append([Double(column) / Double(columns), Double(row) * height, 1 / Double(columns), height])
                        }
                    }
                    add(cells)
                    add(transpose(cells), aspect: [3, 4])
                    return
                }
                for next in 1...remaining { compositions(remaining - next, rows + [next]) }
            }
            compositions(count, [])
            var dominant = [[0.0, 0.0, 2.0 / 3.0, 1.0]]
            for index in 0..<(count - 1) {
                dominant.append([2.0 / 3.0, Double(index) / Double(count - 1), 1.0 / 3.0, 1.0 / Double(count - 1)])
            }
            let mirrored = dominant.map { [max(0, 1 - $0[0] - $0[2]), $0[1], $0[2], $0[3]] }
            add(dominant)
            add(mirrored)
            add(transpose(dominant), aspect: [3, 4])
            add(transpose(mirrored), aspect: [3, 4])
            for (index, key) in layouts.keys.sorted().enumerated() {
                let layout = layouts[key]!
                // FNV-1a is explicitly defined here; unlike Hasher it is stable across launches.
                let hash = key.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
                templates.append(CollageTemplate(id: "builtin-\(count)-\(String(hash, radix: 16))", name: "\(count) 张 · \(index + 1)", aspect: layout.1, cells: layout.0))
            }
        }
        return templates
    }()
}

struct TemplateSource: Codable, Identifiable {
    let id: String
    var title: String
    let url: URL?
    var templates: [CollageTemplate]
}

struct CatalogTemplate: Identifiable {
    let sourceID: String
    let sourceName: String
    let template: CollageTemplate
    var id: String { "\(sourceID.utf8.count):\(sourceID)\(template.id)" }
}

@MainActor
final class TemplateStore: ObservableObject {
    @Published private(set) var sources: [TemplateSource] = []
    @Published private(set) var loadError: String?
    private let fileURL: URL
    private var readable = true

    private struct Snapshot: Codable {
        let version: Int
        let sources: [TemplateSource]
    }

    init(directory: URL? = nil) {
        let directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MixPhoto", isDirectory: true)
        fileURL = directory.appendingPathComponent("templates.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fileURL))
            guard snapshot.version == 1 else { throw MixError("不支持的模板缓存版本。") }
            var sourceIDs = Set<String>()
            for source in snapshot.sources {
                guard !source.id.isEmpty, source.id != "builtin", sourceIDs.insert(source.id).inserted else { throw MixError("模板缓存来源重复或无效。") }
                if let url = source.url { _ = try TemplateLibrary.subscriptionURL(url.absoluteString) }
                guard !source.templates.isEmpty, source.url == nil || source.templates.count <= 256 else { throw MixError("模板缓存内容无效。") }
                var ids = Set<String>()
                for template in source.templates {
                    try TemplateLibrary.validate(template)
                    guard ids.insert(template.id).inserted else { throw MixError("模板缓存 id 重复。") }
                }
            }
            sources = snapshot.sources
        } catch {
            readable = false
            loadError = "无法读取已保存模板，原文件保持不变，暂不允许覆盖：\(error.localizedDescription)"
        }
    }

    var catalog: [CatalogTemplate] {
        TemplateLibrary.builtins.map { CatalogTemplate(sourceID: "builtin", sourceName: "内置", template: $0) }
            + sources.flatMap { source in source.templates.map { CatalogTemplate(sourceID: source.id, sourceName: source.title, template: $0) } }
    }

    func importedTemplate(id: String) -> CollageTemplate? {
        sources.first(where: { $0.id == "local" })?.templates.first(where: { $0.id == id })
    }

    func importTemplate(_ template: CollageTemplate, replacing: Bool = false) throws {
        try TemplateLibrary.validate(template)
        var next = sources
        if let index = next.firstIndex(where: { $0.id == "local" }) {
            if let item = next[index].templates.firstIndex(where: { $0.id == template.id }) {
                guard replacing else { throw MixError("本地已有同 id 模板，请先确认替换。") }
                next[index].templates[item] = template
            } else { next[index].templates.append(template) }
        } else {
            next.append(TemplateSource(id: "local", title: "本地导入", url: nil, templates: [template]))
        }
        try commit(next)
    }

    func subscribe(_ text: String) async throws {
        let url = try TemplateLibrary.subscriptionURL(text)
        let data = try await SubscriptionDownload.fetch(url)
        try installSubscription(data, url: url)
    }

    func installSubscription(_ data: Data, url: URL) throws {
        _ = try TemplateLibrary.subscriptionURL(url.absoluteString)
        let templates = try TemplateLibrary.decodeSubscription(data)
        var next = sources
        if let index = next.firstIndex(where: { $0.url == url }) {
            next[index].templates = templates
        } else {
            next.append(TemplateSource(id: UUID().uuidString, title: url.host ?? "订阅", url: url, templates: templates))
        }
        try commit(next)
    }

    func refresh(id: String) async throws {
        guard let source = sources.first(where: { $0.id == id }), let url = source.url else { throw MixError("该订阅已移除。") }
        let data = try await SubscriptionDownload.fetch(url)
        try replaceSubscription(id: id, data: data)
    }

    func replaceSubscription(id: String, data: Data) throws {
        let templates = try TemplateLibrary.decodeSubscription(data)
        var next = sources
        guard let index = next.firstIndex(where: { $0.id == id && $0.url != nil }) else { throw MixError("该订阅已移除。") }
        next[index].templates = templates
        try commit(next)
    }

    func removeSource(id: String) throws { try commit(sources.filter { $0.id != id }) }

    private func commit(_ next: [TemplateSource]) throws {
        guard readable else { throw MixError(loadError ?? "模板缓存不可写。") }
        let data = try JSONEncoder().encode(Snapshot(version: 1, sources: next))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        sources = next
    }
}

/// A serial delegate keeps the complete response bounded, including chunked responses.
private final class SubscriptionDownload: NSObject, URLSessionDataDelegate {
    private var data = Data()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?

    static func fetch(_ url: URL) async throws -> Data {
        let download = SubscriptionDownload()
        return try await withCheckedThrowingContinuation { continuation in
            download.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: download, delegateQueue: queue)
            download.session = session
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            session.dataTask(with: request).resume()
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.invalidateAndCancel()
        session = nil
        continuation.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, (try? TemplateLibrary.subscriptionURL(url.absoluteString)) != nil else {
            completionHandler(nil)
            finish(.failure(MixError("订阅重定向到非 HTTPS 或无效地址，已拒绝。")))
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            completionHandler(.cancel)
            finish(.failure(MixError("订阅服务器返回失败状态：\((response as? HTTPURLResponse)?.statusCode ?? 0)。")))
            return
        }
        guard response.expectedContentLength <= Int64(TemplateLibrary.maximumBytes) else {
            completionHandler(.cancel)
            finish(.failure(MixError("订阅不能超过 1 MiB。")))
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard continuation != nil else { return }
        guard chunk.count <= TemplateLibrary.maximumBytes - data.count else {
            finish(.failure(MixError("订阅不能超过 1 MiB。")))
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        else { finish(.success(data)) }
    }
}

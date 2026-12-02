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
        if let shapes = template.shapes {
            guard shapes.count == template.cells.count else { throw invalid("shapes 数量必须与 cells 一致。") }
            for shape in shapes where shape.kind == .polygon {
                guard let points = shape.points, (3...32).contains(points.count),
                      points.allSatisfy({ $0.count == 2 && $0.allSatisfy({ $0.isFinite && (0...1).contains($0) }) }) else {
                    throw invalid("多边形需要 3–32 个位于 0–1 范围的 [x,y] 顶点。")
                }
                let area = points.indices.reduce(0.0) { sum, index in
                    let next = points[(index + 1) % points.count]
                    return sum + points[index][0] * next[1] - next[0] * points[index][1]
                }
                guard abs(area) > 1e-9 else { throw invalid("多边形面积不能为零。") }
            }
        }
        if template.layoutAxis != nil || template.bands != nil {
            guard let axis = template.layoutAxis, ["rows", "columns"].contains(axis),
                  let bands = template.bands, !bands.isEmpty,
                  bands.allSatisfy({ (1...6).contains($0) }), bands.reduce(0, +) == template.cells.count else {
                throw invalid("自适应布局需要 rows/columns 轴以及格数总和正确的 bands。")
            }
        }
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
                if width > epsilon && height > epsilon && template.allowsOverlap != true {
                    throw invalid("第 \(index + 1) 格与其他格子内部重叠；如需叠层请显式设置 allowsOverlap。")
                }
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
        func addRows(_ bands: [Int], name: String, transpose: Bool = false, rounded: Bool = false) {
            var cells: [[Double]] = []
            let rowWeights = bands.map { 1 / Double($0) }
            let height = rowWeights.reduce(0, +)
            var y = 0.0
            for (row, columns) in bands.enumerated() {
                let h = rowWeights[row] / height
                for column in 0..<columns { cells.append([Double(column) / Double(columns), y, 1 / Double(columns), h]) }
                y += h
            }
            if transpose { cells = cells.map { [$0[1], $0[0], $0[3], $0[2]] } }
            let id = "rows-" + bands.map(String.init).joined(separator: "-") + (transpose ? "-t" : "") + (rounded ? "-r" : "")
            templates.append(CollageTemplate(id: id, name: name, aspect: transpose ? [height, 1] : [1, height], cells: cells,
                shapes: rounded ? Array(repeating: .rounded, count: cells.count) : nil,
                layoutAxis: transpose ? "columns" : "rows", bands: bands))
        }
        addRows([2], name: "双列 · 截图横拼")
        addRows([2], name: "双行 · 上下拼接", transpose: true)
        addRows([2], name: "圆角双列", rounded: true)
        addRows([3], name: "三列 · 等宽")
        addRows([3], name: "三行 · 等高", transpose: true)
        addRows([1, 2], name: "上主图 · 下双图")
        addRows([2, 1], name: "上双图 · 下主图")
        addRows([1, 2], name: "左主图 · 右双图", transpose: true)
        addRows([2, 1], name: "左双图 · 右主图", transpose: true)
        addRows([2, 2], name: "四格 · 均衡网格")
        addRows([2, 2], name: "四格 · 圆角网格", rounded: true)
        addRows([1, 3], name: "主图与三张辅图")
        addRows([1, 3], name: "左主图与三张辅图", transpose: true)
        addRows([2, 3], name: "上双图 · 下三图")
        addRows([3, 2], name: "上三图 · 下双图")
        addRows([2, 3], name: "左双图 · 右三图", transpose: true)
        addRows([3, 2], name: "左三图 · 右双图", transpose: true)
        addRows([3, 3], name: "六格 · 三列两行")
        addRows([3, 3], name: "六格 · 两列三行", transpose: true)
        addRows([3, 3], name: "六格 · 圆角网格", rounded: true)
        let stagger = [[0.0,0,0.34,0.5],[0.34,0,0.66,0.5],[0,0.5,0.66,0.5],[0.66,0.5,0.34,0.5]]
        templates.append(CollageTemplate(id: "stagger-four", name: "四格 · 交错长短", aspect: [1,1], cells: stagger))
        templates.append(CollageTemplate(id: "stagger-four-t", name: "四格 · 交错上下", aspect: [1,1], cells: stagger.map { [$0[1],$0[0],$0[3],$0[2]] }))
        let heroFive = [[0.0,0,0.5,1],[0.5,0,0.25,0.5],[0.75,0,0.25,0.5],[0.5,0.5,0.25,0.5],[0.75,0.5,0.25,0.5]]
        templates.append(CollageTemplate(id: "hero-five", name: "主图与四格", aspect: [1,1], cells: heroFive))
        templates.append(CollageTemplate(id: "hero-five-t", name: "上主图与四格", aspect: [1,1], cells: heroFive.map { [$0[1],$0[0],$0[3],$0[2]] }))

        func polygons(_ global: [[[Double]]], id: String, name: String) -> CollageTemplate {
            var cells: [[Double]] = [], shapes: [MaskShape] = []
            for vertices in global {
                let centerX = vertices.map { $0[0] }.reduce(0,+) / Double(vertices.count)
                let centerY = vertices.map { $0[1] }.reduce(0,+) / Double(vertices.count)
                let inset = vertices.map { [centerX + ($0[0] - centerX) * 0.96, centerY + ($0[1] - centerY) * 0.96] }
                let x = inset.map { $0[0] }.min()!, y = inset.map { $0[1] }.min()!
                let w = inset.map { $0[0] }.max()! - x, h = inset.map { $0[1] }.max()! - y
                cells.append([x,y,w,h])
                shapes.append(MaskShape(kind: .polygon, points: inset.map { [($0[0]-x)/w,($0[1]-y)/h] }))
            }
            return CollageTemplate(id: id, name: name, aspect: [1,1], cells: cells, shapes: shapes, allowsOverlap: true)
        }
        templates.append(polygons([
            [[0,0],[0.65,0],[0.45,0.48],[0,0.30]],
            [[0.65,0],[1,0],[1,0.66],[0.45,0.48]],
            [[0,0.30],[0.45,0.48],[0.25,1],[0,1]],
            [[0.45,0.48],[1,0.66],[1,1],[0.25,1]]
        ], id: "slanted-four", name: "四格 · 斜切组合"))
        var corner = [[0.0,0.0],[0.5,0.0]]
        for step in 0...8 {
            let angle = -Double.pi / 2 - Double(step) * Double.pi / 16
            corner.append([0.5 + 0.28 * cos(angle), 0.5 + 0.28 * sin(angle)])
        }
        corner.append([0,0.5])
        var focus = polygons([corner, Array(corner.map { [1-$0[0],$0[1]] }.reversed()),
                              Array(corner.map { [$0[0],1-$0[1]] }.reversed()), corner.map { [1-$0[0],1-$0[1]] }],
                             id: "circle-five", name: "四角与中心圆形")
        focus.cells.append([0.25,0.25,0.5,0.5]); focus.shapes?.append(.ellipse)
        templates.append(focus)
        templates.append(polygons([
            [[0.5,0],[1,0],[1,0.36],[0.75,0.43],[0.5,0.24]],
            [[1,0.36],[1,1],[0.66,0.73],[0.75,0.43]],
            [[1,1],[0,1],[0.34,0.73],[0.66,0.73]],
            [[0,1],[0,0.36],[0.25,0.43],[0.34,0.73]],
            [[0,0.36],[0,0],[0.5,0],[0.5,0.24],[0.25,0.43]],
            [[0.5,0.24],[0.75,0.43],[0.66,0.73],[0.34,0.73],[0.25,0.43]]
        ], id: "pentagon-six", name: "六格 · 五边形环绕"))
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

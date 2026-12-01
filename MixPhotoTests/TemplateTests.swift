import XCTest
@testable import MixPhoto

final class TemplateTests: XCTestCase {
    func testBuiltinsCoverEveryCountWithoutDuplicatesAndIncludeTransposes() throws {
        var ids = Set<String>()
        for count in 2...6 {
            let templates = TemplateLibrary.builtins.filter { $0.cells.count == count }
            XCTAssertFalse(templates.isEmpty)
            let keys = Set(templates.map { TemplateLibrary.layoutKey($0.cells) })
            XCTAssertEqual(keys.count, templates.count)
            for template in templates {
                try TemplateLibrary.validate(template)
                XCTAssertTrue(ids.insert(template.id).inserted)
                let transposed = template.cells.map { [$0[1], $0[0], $0[3], $0[2]] }
                XCTAssertTrue(keys.contains(TemplateLibrary.layoutKey(transposed)), template.id)
            }
            // All ordered positive compositions appear, including unequal row lengths.
            for mask in 0..<(1 << (count - 1)) {
                var rows = [1]
                for bit in 0..<(count - 1) {
                    if mask & (1 << bit) != 0 { rows.append(1) }
                    else { rows[rows.count - 1] += 1 }
                }
                var cells: [[Double]] = []
                for (row, columns) in rows.enumerated() {
                    for column in 0..<columns {
                        cells.append([Double(column) / Double(columns), Double(row) / Double(rows.count), 1 / Double(columns), 1 / Double(rows.count)])
                    }
                }
                XCTAssertTrue(keys.contains(TemplateLibrary.layoutKey(cells)), "\(rows)")
            }
        }
    }

    func testValidDuoAndValidationFailures() throws {
        let duo = try TemplateLibrary.decodeTemplate(Data(TemplateLibrary.example.utf8))
        XCTAssertEqual(duo.cells, [[0, 0, 0.5, 1], [0.5, 0, 0.5, 1]])
        var invalid = duo
        invalid.cells[1][0] = 0.4
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.cells[0] = [0, 0, 0, 1]
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.cells[0][0] = -0.01
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.cells[1][2] = 0.6
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.aspect = [Double.infinity, 3]
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.aspect = [5, 1]
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.id = " \n"
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.cells = [[0, 0, 1, 1]]
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        invalid = duo; invalid.version = 2
        XCTAssertThrowsError(try TemplateLibrary.validate(invalid))
        // Deliberate whitespace is valid.
        var spaced = duo
        spaced.cells = [[0, 0, 0.4, 1], [0.6, 0, 0.4, 1]]
        XCTAssertNoThrow(try TemplateLibrary.validate(spaced))
    }

    func testInputBoundsAndHTTPS() throws {
        XCTAssertThrowsError(try TemplateLibrary.decodeTemplate(Data(repeating: 32, count: TemplateLibrary.maximumBytes + 1)))
        XCTAssertThrowsError(try TemplateLibrary.subscriptionURL("http://example.com/templates.json"))
        XCTAssertThrowsError(try TemplateLibrary.subscriptionURL("https://user:secret@example.com/templates.json"))
        XCTAssertThrowsError(try TemplateLibrary.subscriptionURL("file:///templates.json"))
        XCTAssertEqual(try TemplateLibrary.subscriptionURL(" https://example.com/a.json \n").host, "example.com")
        XCTAssertThrowsError(try TemplateLibrary.decodeSubscription(Data("{\"version\":1,\"templates\":[]}".utf8)))
        let duo = try TemplateLibrary.decodeTemplate(Data(TemplateLibrary.example.utf8))
        XCTAssertThrowsError(try TemplateLibrary.decodeSubscription(subscriptionData([duo, duo])))
        XCTAssertThrowsError(try TemplateLibrary.decodeSubscription(subscriptionData((0...256).map { index in
            var template = duo; template.id = "item-\(index)"; return template
        })))
    }

    @MainActor
    func testPersistedImportRequiresConfirmationAndSourceIDsAreIsolated() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TemplateStore(directory: directory)
        let duo = try TemplateLibrary.decodeTemplate(Data(TemplateLibrary.example.utf8))
        try store.importTemplate(duo)
        var replacement = duo; replacement.name = "替换双列"
        XCTAssertThrowsError(try store.importTemplate(replacement))
        XCTAssertEqual(store.importedTemplate(id: duo.id)?.name, duo.name)
        try store.importTemplate(replacement, replacing: true)
        let urlA = URL(string: "https://example.com/a.json")!
        let urlB = URL(string: "https://example.com/b.json")!
        try store.installSubscription(subscriptionData([duo]), url: urlA)
        try store.installSubscription(subscriptionData([duo]), url: urlB)
        let matches = store.catalog.filter { $0.template.id == duo.id }
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(Set(matches.map(\.id)).count, 3)
        let reloaded = TemplateStore(directory: directory)
        XCTAssertNil(reloaded.loadError)
        XCTAssertEqual(reloaded.sources.count, 3)
        XCTAssertEqual(reloaded.importedTemplate(id: duo.id)?.name, replacement.name)
        let sourceA = try XCTUnwrap(store.sources.first(where: { $0.url == urlA }))
        try store.removeSource(id: sourceA.id)
        XCTAssertEqual(store.sources.count, 2)
        XCTAssertNotNil(store.importedTemplate(id: duo.id))
        XCTAssertTrue(store.sources.contains(where: { $0.url == urlB }))
    }

    @MainActor
    func testInvalidRefreshLeavesMemoryAndAtomicCacheUnchanged() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TemplateStore(directory: directory)
        let duo = try TemplateLibrary.decodeTemplate(Data(TemplateLibrary.example.utf8))
        try store.installSubscription(subscriptionData([duo]), url: URL(string: "https://example.com/a.json")!)
        let source = try XCTUnwrap(store.sources.first)
        let cache = directory.appendingPathComponent("templates.json")
        let before = try Data(contentsOf: cache)
        var overlap = duo; overlap.id = "overlap"; overlap.cells[1][0] = 0.3
        XCTAssertThrowsError(try store.replaceSubscription(id: source.id, data: subscriptionData([duo, overlap])))
        XCTAssertEqual(store.sources.first?.templates, [duo])
        XCTAssertEqual(try Data(contentsOf: cache), before)
        XCTAssertThrowsError(try store.replaceSubscription(id: source.id, data: subscriptionData([duo, duo])))
        XCTAssertEqual(try Data(contentsOf: cache), before)
        var updated = duo; updated.name = "已更新"
        try store.replaceSubscription(id: source.id, data: subscriptionData([updated]))
        XCTAssertEqual(TemplateStore(directory: directory).sources.first?.templates, [updated])
    }

    @MainActor
    func testDiskFailureDoesNotChangeCatalog() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // A file where a directory is required forces a real persistence failure.
        try Data("occupied".utf8).write(to: directory)
        let store = TemplateStore(directory: directory)
        let duo = try TemplateLibrary.decodeTemplate(Data(TemplateLibrary.example.utf8))
        XCTAssertThrowsError(try store.importTemplate(duo))
        XCTAssertTrue(store.sources.isEmpty)
    }

    @MainActor
    func testUnreadableCacheIsNotSilentlyOverwritten() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = directory.appendingPathComponent("templates.json")
        let original = Data("invalid cached JSON".utf8)
        try original.write(to: cache)
        let store = TemplateStore(directory: directory)
        XCTAssertNotNil(store.loadError)
        let duo = try TemplateLibrary.decodeTemplate(Data(TemplateLibrary.example.utf8))
        XCTAssertThrowsError(try store.importTemplate(duo))
        XCTAssertEqual(try Data(contentsOf: cache), original)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MixPhoto-templates-\(UUID().uuidString)", isDirectory: true)
    }

    private func subscriptionData(_ templates: [CollageTemplate]) throws -> Data {
        struct Document: Encodable { let version = 1; let templates: [CollageTemplate] }
        return try JSONEncoder().encode(Document(templates: templates))
    }
}

import Testing
import Foundation
@testable import MindboxLogger

@Suite("Log file directory: names, order, create", .tags(.storage))
final class LogFileDirectoryTests {

    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LogFileDirectoryTests-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func filesAreInNumericSequenceOrderAndForeignNamesAreIgnored() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["app-10-1.jsonl", "app-2-9999999999999.jsonl", "app-x-1.jsonl", "nse-1-1.jsonl", "app-1-1.txt", "app-3.jsonl"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        #expect(try LogFileDirectory(url: root).files() == [
            LogFile(url: root.appendingPathComponent("app-2-9999999999999.jsonl"), sequence: 2),
            LogFile(url: root.appendingPathComponent("app-10-1.jsonl"), sequence: 10)
        ])
    }

    @Test func createdFileIsEmptyAndNamedBySequenceAndCreationTime() throws {
        let directory = LogFileDirectory(url: root.appendingPathComponent("v1", isDirectory: true))
        let file = try directory.create(sequence: 3, now: 1_765_792_800_123)
        #expect(file.sequence == 3)
        #expect(file.url.lastPathComponent == "app-3-1765792800123.jsonl")
        #expect(try Data(contentsOf: file.url).isEmpty)
        #expect(try directory.files() == [file])
    }

    @Test func cachesDirectoryIsLibraryCachesMindboxLogsV1() {
        #expect(LogFileDirectory.caches().url.path.hasSuffix("Library/Caches/Mindbox/Logs/v1"))
    }
}

import Testing
import Foundation
@testable import MindboxLogger

@Suite("Legacy log store cleanup: the Core Data files go, everything else stays", .tags(.storage))
final class LegacyLogStoreCleanupTests {

    private static let legacyNames = ["CDLogMessage.sqlite", "CDLogMessage.sqlite-shm", "CDLogMessage.sqlite-wal"]

    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LegacyLogStoreCleanupTests-\(UUID().uuidString)", isDirectory: true)
    private let console = RecordingLogConsole()

    private var errorConsole: LogStoreErrorConsole {
        LogStoreErrorConsole(console: console, level: { .error }, now: Date.init)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func removesAllThreeFilesInBothDirectories() throws {
        let directories = try ["group", "caches"].map(makeDirectory)
        try directories.forEach { try seed(Self.legacyNames, in: $0) }
        LegacyLogStoreCleanup(directories: directories).run(errorConsole: errorConsole)
        #expect(try directories.map(fileNames) == [[], []])
    }

    @Test func missingFilesAreNotAnError() throws {
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        let present = try makeDirectory("caches")
        try seed(["CDLogMessage.sqlite-shm"], in: present)
        LegacyLogStoreCleanup(directories: [missing, present]).run(errorConsole: errorConsole)
        #expect(try fileNames(in: present) == [])
        #expect(console.lines == [])
    }

    @Test func leavesOtherFilesAlone() throws {
        let directory = try makeDirectory("group")
        try seed(Self.legacyNames + ["MBDatabase.sqlite"], in: directory)
        LegacyLogStoreCleanup(directories: [directory]).run(errorConsole: errorConsole)
        #expect(try fileNames(in: directory) == ["MBDatabase.sqlite"])
    }

    private func makeDirectory(_ name: String) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func seed(_ names: [String], in directory: URL) throws {
        for name in names {
            try Data("x".utf8).write(to: directory.appendingPathComponent(name))
        }
    }

    private func fileNames(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }
}

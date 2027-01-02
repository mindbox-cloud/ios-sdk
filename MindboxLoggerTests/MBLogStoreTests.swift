import Testing
import Foundation
@_spi(Internal) @testable import MindboxLogger

@Suite("MBLogStore: the public log API over the log files", .tags(.storage))
struct MBLogStoreTests {

    private static let base = Date(timeIntervalSince1970: 1_765_792_800.25)

    private let isolated = IsolatedMBLogStore()

    private var store: MBLogStore {
        isolated.store
    }

    @Test("An app updated from a version with the old logs loses their files, and only them")
    func startupRemovesTheLegacyCoreDataLogFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MBLogStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = ["missing", "group", "caches"].map { root.appendingPathComponent($0, isDirectory: true) }
        for folder in folders.dropFirst() {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["CDLogMessage.sqlite", "CDLogMessage.sqlite-wal", "CDLogMessage.sqlite-shm", "MBDatabase.sqlite"] {
                try Data("x".utf8).write(to: folder.appendingPathComponent(name))
            }
        }

        let started = IsolatedMBLogStore(legacyLocations: folders)
        started.queue.sync {}

        for folder in folders.dropFirst() {
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["MBDatabase.sqlite"])
        }
    }

    @Test func legacyFileThatCannotBeRemovedAtStartupIsNamedOnTheConsole() throws {
        let legacy = FileManager.default.temporaryDirectory
            .appendingPathComponent("MBLogStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: legacy) }
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let locked = legacy.appendingPathComponent("CDLogMessage.sqlite")
        try Data("x".utf8).write(to: locked)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        let started = IsolatedMBLogStore(legacyLocations: [legacy])
        started.queue.sync {}
        #expect(started.console.lines.map(\.record.message) == [
            "Log store error: remove CDLogMessage.sqlite NSCocoaErrorDomain 513 / NSPOSIXErrorDomain 1"
        ])
    }

    @Test func exportSaysHowManyLinesCouldNotBeWrittenAndWhy() throws {
        try setFolderPermissions(0o500)
        defer { try? setFolderPermissions(0o700) }
        append("Test message 1", at: Self.base)
        append("Test message 2", at: Self.base)
        let export = try store.export(from: Self.base, to: Self.base, byteLimit: 800_000)
        #expect(export.lines.isEmpty)
        #expect(export.dropReport == "2025-12-15T10:00:00.250Z | error | loggerDatabase | dropped 2 lines: open NSCocoaErrorDomain 513 / NSPOSIXErrorDomain 13")
    }

    @Test func exportThatCannotReadTheFolderAlsoSaysWhyLinesWereNotWritten() throws {
        try setFolderPermissions(0o300)
        defer { try? setFolderPermissions(0o700) }
        append("Test message 1", at: Self.base)
        let folderCodes = "NSCocoaErrorDomain 257 / NSPOSIXErrorDomain 13"
        #expect(throws: LogReadFailure(errorDescription: "list \(folderCodes), dropped 1 lines: open \(folderCodes)")) {
            try store.export(from: Self.base, to: Self.base, byteLimit: 800_000)
        }
    }

    private func setFolderPermissions(_ permissions: Int) throws {
        let folder = isolated.directory.url.path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder)
    }

    private func append(_ message: String, at date: Date) {
        store.append(level: .debug, category: .general, message: message, date: date, consoleSubsystem: nil)
    }
}

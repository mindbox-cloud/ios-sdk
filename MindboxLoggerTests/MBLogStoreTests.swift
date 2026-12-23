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

    @Test func fetchPeriodDescendingReversesTheOrder() throws {
        let times = (0...4).map { Self.base.addingTimeInterval(Double($0) * 30) }
        for (index, time) in times.enumerated() {
            append("Test message \(index)", at: time)
        }
        let ascending = try store.fetchPeriod(times[1], times[3])
        let descending = try store.fetchPeriod(times[1], times[3], ascending: false)
        #expect(ascending.map(\.message) == ["Test message 1", "Test message 2", "Test message 3"])
        #expect(ascending.map(\.timestamp) == [times[1], times[2], times[3]])
        #expect(descending.map(\.message) == ["Test message 3", "Test message 2", "Test message 1"])
    }

    @Test func deleteAllEmptiesTheStoreAndCompletesWithoutBlocking() throws {
        append("Test message", at: Self.base)
        let storeBusy = DispatchSemaphore(value: 0)
        let deleteAllBlocked = Locked(wrappedValue: false)
        isolated.queue.async { deleteAllBlocked.wrappedValue = storeBusy.wait(timeout: .now() + 30) == .timedOut }
        try store.deleteAll()
        storeBusy.signal()
        #expect(try store.fetchPeriod(.distantPast, .distantFuture).isEmpty)
        #expect(!deleteAllBlocked.wrappedValue)
        #expect(try isolated.directory.files().isEmpty)
    }

    @Test func startupRemovesTheLegacyCoreDataLogFiles() throws {
        let legacy = FileManager.default.temporaryDirectory
            .appendingPathComponent("MBLogStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: legacy) }
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        for name in ["CDLogMessage.sqlite", "CDLogMessage.sqlite-wal", "CDLogMessage.sqlite-shm"] {
            try Data("x".utf8).write(to: legacy.appendingPathComponent(name))
        }
        let started = IsolatedMBLogStore(legacyLocations: [legacy])
        started.queue.sync {}
        #expect(try FileManager.default.contentsOfDirectory(atPath: legacy.path) == [])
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

    @Test func fetchPeriodReturnsTheLevelAndCategoryOfEachLine() throws {
        store.append(level: .error, category: .network, message: "Request failed", date: Self.base, consoleSubsystem: nil)
        store.append(level: .info, category: .delivery, message: "Delivered", date: Self.base.addingTimeInterval(1), consoleSubsystem: nil)
        let messages = try store.fetchPeriod(Self.base, Self.base.addingTimeInterval(1))
        #expect(messages.map(\.level) == [.error, .info])
        #expect(messages.map(\.category) == ["network", "delivery"])
    }

    @Test(arguments: [(800_000, 3, false), (133, 2, true)])
    func exportStartsWithTheCoveringLaunchLineKeepsTheLinesThatFitTheByteLimitAndSaysWhetherTheRestWasCut(byteLimit: Int, keptLines: Int, isTruncated: Bool) throws {
        append("Test message 1", at: Self.base)
        append("Test message 2", at: Self.base.addingTimeInterval(10))
        append("Test message 3", at: Self.base.addingTimeInterval(20))
        let export = try store.export(from: Self.base.addingTimeInterval(5), to: Self.base.addingTimeInterval(20), byteLimit: byteLimit)
        #expect(export.lines == Array([
            "2025-12-15T10:00:00.250Z | launch | sdk 2.18.0, app 1.0 (1), iOS 26.0.0, m",
            "2025-12-15T10:00:10.250Z | debug | general | Test message 2",
            "2025-12-15T10:00:20.250Z | debug | general | Test message 3"
        ].prefix(keptLines)))
        #expect(export.isTruncated == isTruncated)
    }

    @Test func exportOfAWindowWithoutRecordsHasNoLines() throws {
        append("Test message 1", at: Self.base)
        append("Test message 2", at: Self.base.addingTimeInterval(20))
        let export = try store.export(from: Self.base.addingTimeInterval(5), to: Self.base.addingTimeInterval(10), byteLimit: 800_000)
        #expect(export.lines.isEmpty)
        #expect(export.firstLogTime == Self.base)
        #expect(export.lastLogTime == Self.base.addingTimeInterval(20))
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

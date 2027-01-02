import Testing
import Foundation
@testable import MindboxLogger

@Suite("Log file store: write, rotate, quota", .tags(.storage))
final class LogFileStoreTests {

    private static let clock = Date(timeIntervalSince1970: 1_765_792_800)
    private static let launchTime: Int64 = 1_765_792_800_000
    private static let recordTime: Int64 = 1_765_792_800_123
    private static let diskFull = NSError(domain: "TestDisk", code: 28)

    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LogFileStoreTests-\(UUID().uuidString)", isDirectory: true)
    private let queue = DispatchQueue(label: "LogFileStoreTests")
    private let console = RecordingLogConsole()

    private var directory: LogFileDirectory {
        LogFileDirectory(url: root.appendingPathComponent("v1", isDirectory: true))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func newFileIsNumberedAfterTheLargestStoredOneAndTheOldestGoWhenTheStoreStartsOverTheQuota() throws {
        let launch = try Self.launch("first")
        let record = try Self.record(1)
        let fullFile = Data(repeating: UInt8(ascii: "x"), count: 1023) + Data("\n".utf8)
        for sequence in 3...7 {
            try fullFile.write(to: directory.create(sequence: sequence, now: 1).url)
        }
        makeStore(fileLimit: 1024, quota: 4096, launch: launch).append(record)
        queue.sync {}
        let files = try directory.files()
        #expect(files.map(\.sequence) == [4, 5, 6, 7, 8])
        #expect(try decodedLines(of: #require(files.last)) == [.launch(time: Self.launchTime, launch), .record(record)])
    }

    @Test func rotatesAtFileLimitAndSplitsABurstAtTheBoundary() throws {
        let launch = try Self.launch("first")
        let store = makeStore(fileLimit: 1024, launch: launch)
        let records = try (1...41).map { try Self.record($0, time: Self.recordTime + Int64($0)) }
        store.append(records[0])
        queue.sync {}
        queue.sync { records.dropFirst().forEach { store.append($0) } }
        queue.sync {}
        let files = try directory.files()
        let lines = try files.map { try decodedLines(of: $0) }
        let expectedRecords: [LogLine?] = records.map { .record($0) }
        #expect(files.map(\.sequence) == [1, 2, 3, 4, 5, 6])
        #expect(try files.map { try Data(contentsOf: $0.url).count } == [1024, 1024, 1024, 1024, 1024, 324])
        #expect(lines.map { $0.first ?? nil } == Array(repeating: .launch(time: Self.launchTime, launch), count: 6))
        #expect(lines.flatMap { $0.dropFirst() } == expectedRecords)
    }

    @Test func fileCreatedByARotationWhoseOpenFailedStartsWithTheLaunchLineWhenReused() throws {
        let disk = DiskSpy()
        var currentTime = Self.clock
        let launch = try Self.launch("first")
        let records = try (1...3).map { try Self.record($0) }
        let firstChunk = LogLine.launch(time: Self.launchTime, launch).encoded().count + LogLine.record(records[0]).encoded().count
        let store = makeStore(fileLimit: firstChunk + 1, launch: launch, now: { currentTime }, openWriter: disk.open)
        store.append(records[0])
        queue.sync {}
        disk.openError = NSError(domain: "TestOpen", code: 24)
        store.append(records[1])
        queue.sync {}
        disk.openError = nil
        currentTime = Self.clock.addingTimeInterval(1)

        store.append(records[2])
        queue.sync {}

        let files = try directory.files()
        #expect(files.map(\.sequence) == [1, 2])
        #expect(try decodedLines(of: #require(files.last)) == [.launch(time: Self.launchTime, launch), .record(records[2])])
    }

    @Test func reopenStartsWithNewlineWhenLastLineIsTorn() throws {
        let launch = try Self.launch("first")
        let record = try Self.record(1)
        let torn = "{\"time\":1,\"level\":\"info\",\"categ"
        let file = try directory.create(sequence: 1, now: 1)
        try Data(torn.utf8).write(to: file.url)
        makeStore(launch: launch).append(record)
        queue.sync {}
        #expect(try lines(of: file).first == torn)
        #expect(try Array(decodedLines(of: file).dropFirst()) == [.launch(time: Self.launchTime, launch), .record(record)])
    }

    @Test func recordStampedBeforeTheFirstAppendedOneSortsAfterThisRunsLaunchLine() throws {
        let previous = try Self.launch("previous")
        let current = try Self.launch("current")
        makeStore(launch: previous, now: { Self.clock.addingTimeInterval(-60) }).append(try Self.record(0, time: 1_765_792_740_000))
        queue.sync {}
        let store = makeStore(launch: current)
        let arrivedFirst = try Self.record(1, time: 1_765_792_800_100)
        let stampedFirst = try Self.record(2, time: 1_765_792_800_099)
        store.append(arrivedFirst)
        store.append(stampedFirst)
        #expect(try store.read { try $0.window(from: 1_765_792_800_099, to: .max).lines } == [
            .launch(time: Self.launchTime, current), .record(stampedFirst), .record(arrivedFirst)
        ])
    }

    @Test func repeatedWriteErrorsAreNeverRetriedAndTheReportCarriesTheTotal() throws {
        let disk = DiskSpy()
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, openWriter: disk.open)
        let records = try (0...8).map { try Self.record($0) }
        store.append(records[0])
        queue.sync {}
        disk.writeErrors = [Self.diskFull, Self.diskFull]

        queue.sync { records[1...3].forEach { store.append($0) } }
        queue.sync {}
        store.perform {}
        queue.sync {}
        #expect(disk.writeCount == 2)

        queue.sync { records[4...5].forEach { store.append($0) } }
        queue.sync {}
        #expect(disk.writeCount == 3)

        queue.sync { records[6...7].forEach { store.append($0) } }
        queue.sync {}
        #expect(disk.writeCount == 4)

        store.append(records[8])
        queue.sync {}
        #expect(disk.writeCount == 5)
        let file = try #require(try directory.files().first)
        #expect(try lines(of: file).map(\.isEmpty) == [false, false, true, false, false, false, false])
        #expect(try decodedLines(of: file) == [
            .launch(time: Self.launchTime, launch),
            .record(records[0]),
            nil,
            .record(LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 5 lines: write TestDisk 28")),
            .record(records[6]),
            .record(records[7]),
            .record(records[8])
        ])
        #expect(console.lines == [storeError("write TestDisk 28"), storeError("write TestDisk 28")])
    }

    @Test(arguments: [(424, 2, true), (423, 2, false), (223, 0, false), (0, 0, false)])
    func writeThatFailsReportsOnlyTheLinesThatDidNotLandAndWritesTheLaunchLineOnce(landedBytes: Int, landedRecords: Int, leavesAnEmptyLine: Bool) throws {
        let disk = DiskSpy()
        disk.writeErrors = [Self.diskFull]
        disk.bytesLandedBeforeWriteError = landedBytes
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, openWriter: disk.open)
        let records = try (1...5).map { try Self.record($0) }
        queue.sync { records[0...3].forEach { store.append($0) } }
        queue.sync {}
        store.append(records[4])
        queue.sync {}
        let report = LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped \(4 - landedRecords) lines: write TestDisk 28")
        let landed: [LogLine?] = [.launch(time: Self.launchTime, launch)] + records.prefix(landedRecords).map { .record($0) }
        #expect(try decodedLines(of: #require(directory.files().first)) == landed + (leavesAnEmptyLine ? [nil] : []) + [.record(report), .record(records[4])])
        #expect(try store.read { try $0.window(from: Self.recordTime, to: Self.recordTime).lines } == landed + [.record(records[4])])
    }

    @Test func reportThatLandedBeforeTheWriteFailedIsNotCarriedIntoTheNextReport() throws {
        let disk = DiskSpy()
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, openWriter: disk.open)
        let records = try (0...3).map { try Self.record($0) }
        let firstReport = LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 1 lines: write TestDisk 28")
        store.append(records[0])
        queue.sync {}
        disk.writeErrors = [Self.diskFull]
        store.append(records[1])
        queue.sync {}
        disk.writeErrors = [NSError(domain: "TestDisk", code: 5)]
        disk.bytesLandedBeforeWriteError = 1 + LogLine.record(firstReport).encoded().count
        store.append(records[2])
        queue.sync {}
        store.append(records[3])
        queue.sync {}
        #expect(try decodedLines(of: #require(directory.files().first)) == [
            .launch(time: Self.launchTime, launch),
            .record(records[0]),
            nil,
            .record(firstReport),
            nil,
            .record(LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 1 lines: write TestDisk 5")),
            .record(records[3])
        ])
    }

    @Test func openFailureIsRetriedAtMostOncePerSecondAndHoldsNothingBackOnceItIsOver() throws {
        let disk = DiskSpy()
        disk.openError = NSError(domain: "TestOpen", code: 13)
        var currentTime = Self.clock
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, now: { currentTime }, openWriter: disk.open)
        let records = try (1...12).map { try Self.record($0) }
        for record in records.prefix(10) {
            store.append(record)
            queue.sync {}
        }
        #expect(disk.openCount == 1)
        disk.openError = nil
        currentTime = Self.clock.addingTimeInterval(1)
        store.append(records[10])
        queue.sync {}
        #expect(disk.openCount == 2)
        #expect(try decodedLines(of: #require(directory.files().first)) == [
            .launch(time: Self.launchTime, launch),
            .record(LogRecord(time: 1_765_792_801_000, level: .error, category: "loggerDatabase", message: "dropped 10 lines: open TestOpen 13")),
            .record(records[10])
        ])

        currentTime = Self.clock
        try FileManager.default.removeItem(at: directory.url)
        store.append(records[11])
        queue.sync {}
        #expect(try decodedLines(of: #require(directory.files().first)) == [.launch(time: Self.launchTime, launch), .record(records[11])])
    }

    @Test func folderThatCannotBeListedIsAnOpenFailureNotAnEmptyFolderToNumberFromOne() throws {
        _ = try directory.create(sequence: 5, now: 1)
        var currentTime = Self.clock
        let store = makeStore(launch: try Self.launch("first"), now: { currentTime })
        let records = try (1...2).map { try Self.record($0) }
        try setFolderPermissions(0o300)
        store.append(records[0])
        queue.sync {}
        try setFolderPermissions(0o700)
        currentTime = Self.clock.addingTimeInterval(1)
        store.append(records[1])
        queue.sync {}
        let files = try directory.files()
        #expect(files.map(\.sequence) == [5])
        #expect(try decodedLines(of: #require(files.first)).last == .record(records[1]))
    }

    @Test func readFromAnotherThreadDrainsPendingRecordsFirst() throws {
        let launch = try Self.launch("first")
        let record = try Self.record(1)
        let store = makeStore(launch: launch)
        queue.async { store.append(record) }
        let lines = try store.read { try $0.window(from: Self.recordTime, to: Self.recordTime).lines }
        #expect(lines == [.launch(time: Self.launchTime, launch), .record(record)])
    }

    @Test func linesAppendedOverThePendingLimitAreDroppedAndReportedAsBacklogInTheFileAndOnTheConsole() throws {
        let launch = try Self.launch("first")
        let store = makeStore(pendingLimit: 2_500, launch: launch)
        let records = try (1...5).map { try Self.record($0, size: 1_000) }
        queue.sync { records.forEach { store.append($0) } }
        queue.sync {}
        let file = try #require(try directory.files().first)
        #expect(try decodedLines(of: file) == [
            .launch(time: Self.launchTime, launch),
            .record(LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 3 lines: backlog")),
            .record(records[0]),
            .record(records[1])
        ])
        #expect(console.lines == [storeError("dropped 3 lines: backlog")])
    }

    @Test func reportNamesBothTheDiskErrorAndTheBacklogAndTheNextOneOnlyItsOwnReason() throws {
        let disk = DiskSpy()
        disk.openError = NSError(domain: "TestOpen", code: 24)
        var currentTime = Self.clock
        let launch = try Self.launch("first")
        let store = makeStore(pendingLimit: 2_500, launch: launch, now: { currentTime }, openWriter: disk.open)
        let records = try (1...10).map { try Self.record($0, size: 1_000) }
        store.append(records[0])
        queue.sync {}
        queue.sync { records[1...4].forEach { store.append($0) } }
        queue.sync {}
        disk.openError = nil
        currentTime = Self.clock.addingTimeInterval(1)
        store.append(records[5])
        queue.sync {}
        queue.sync { records[6...9].forEach { store.append($0) } }
        queue.sync {}
        #expect(try decodedLines(of: #require(directory.files().first)) == [
            .launch(time: Self.launchTime, launch),
            .record(LogRecord(time: 1_765_792_801_000, level: .error, category: "loggerDatabase", message: "dropped 5 lines: open TestOpen 24, backlog")),
            .record(records[5]),
            .record(LogRecord(time: 1_765_792_801_000, level: .error, category: "loggerDatabase", message: "dropped 2 lines: backlog")),
            .record(records[6]),
            .record(records[7])
        ])
    }

    @Test func messageOverTheLimitIsKeptAsItsHeadSoTheQuotaKeepsEarlierFiles() throws {
        let launch = try Self.launch("first")
        let store = makeStore(fileLimit: 1024, quota: 8192, messageLimit: 1000, launch: launch)
        let earlier = try (1...3).map { try Self.record($0, size: 1024) }
        earlier.forEach { store.append($0) }
        queue.sync {}
        store.append(LogRecord(time: Self.recordTime, level: .info, category: "general", message: String(repeating: "a", count: 8000)))
        queue.sync {}
        let records = try directory.files().flatMap { try decodedLines(of: $0) }.compactMap { line -> LogRecord? in
            guard case let .record(record) = line else { return nil }
            return record
        }
        #expect(records == earlier + [
            LogRecord(time: Self.recordTime, level: .info, category: "general", message: String(repeating: "a", count: 1000) + "… [truncated, 8000 bytes in total]")
        ])
    }

    @Test(arguments: [
        ("abcdef", "abcd… [truncated, 6 bytes in total]"),
        ("abcé", "abc… [truncated, 5 bytes in total]"),
        ("a😀b", "a… [truncated, 6 bytes in total]")
    ])
    func messageOverTheLimitIsCutBeforeACharacterThatCrossesIt(message: String, stored: String) throws {
        let store = makeStore(messageLimit: 4, launch: try Self.launch("first"))
        store.append(LogRecord(time: Self.recordTime, level: .info, category: "general", message: message))
        let lines = try store.read { try $0.window(from: Self.recordTime, to: Self.recordTime).lines }
        #expect(lines.last == .record(LogRecord(time: Self.recordTime, level: .info, category: "general", message: stored)))
    }

    private func makeStore(
        fileLimit: Int = 1_048_576,
        quota: Int = 10_485_760,
        pendingLimit: Int = 8_388_608,
        messageLimit: Int = 524_288,
        launch: LaunchContext,
        now: @escaping () -> Date = { LogFileStoreTests.clock },
        openWriter: @escaping (URL) throws -> LogFileWriting = { try FileHandle(forWritingTo: $0) }
    ) -> LogFileStore {
        LogFileStore(
            directory: directory,
            fileLimit: fileLimit,
            quota: quota,
            pendingLimit: pendingLimit,
            messageLimit: messageLimit,
            launch: launch,
            queue: queue,
            console: console,
            now: now,
            openWriter: openWriter
        )
    }

    private func storeError(_ message: String) -> RecordingLogConsole.Line {
        .init(
            record: LogRecord(time: Self.launchTime, level: .error, category: "loggerDatabase", message: "Log store error: \(message)"),
            subsystem: "cloud.Mindbox"
        )
    }

    private func setFolderPermissions(_ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: directory.url.path)
    }

    private func lines(of file: LogFile) throws -> [String] {
        var lines = String(decoding: try Data(contentsOf: file.url), as: UTF8.self).components(separatedBy: "\n")
        try #require(lines.last == "")
        lines.removeLast()
        return lines
    }

    private func decodedLines(of file: LogFile) throws -> [LogLine?] {
        try lines(of: file).map { Data($0.utf8).withUnsafeBytes { LogLine.decode($0) } }
    }

    private static func launch(_ id: String) throws -> LaunchContext {
        let bare = LaunchContext(id: id, sdk: "2.18.0", bundle: "b", app: "1.0 (1)", os: "26.0.0", model: "")
        let padding = 224 - LogLine.launch(time: recordTime, bare).encoded().count
        try #require(padding >= 0)
        return LaunchContext(id: id, sdk: bare.sdk, bundle: bare.bundle, app: bare.app, os: bare.os, model: String(repeating: "m", count: padding))
    }

    private static func record(_ index: Int, size: Int = 100, time: Int64 = LogFileStoreTests.recordTime) throws -> LogRecord {
        let tag = "r\(index) "
        let padding = size - LogLine.record(LogRecord(time: time, level: .info, category: "general", message: tag)).encoded().count
        try #require(padding >= 0)
        return LogRecord(time: time, level: .info, category: "general", message: tag + String(repeating: "x", count: padding))
    }
}

private final class DiskSpy {
    var openError: Error?
    var writeErrors: [Error] = []
    var bytesLandedBeforeWriteError = 0
    private(set) var openCount = 0
    private(set) var writeCount = 0

    func open(_ url: URL) throws -> LogFileWriting {
        openCount += 1
        if let openError {
            throw openError
        }
        return Writer(disk: self, handle: try FileHandle(forWritingTo: url))
    }

    private func write(_ data: Data, to handle: FileHandle) throws {
        writeCount += 1
        if !writeErrors.isEmpty {
            try handle.write(contentsOf: data.prefix(bytesLandedBeforeWriteError))
            throw writeErrors.removeFirst()
        }
        try handle.write(contentsOf: data)
    }

    private struct Writer: LogFileWriting {
        let disk: DiskSpy
        let handle: FileHandle

        func write(contentsOf data: Data) throws {
            try disk.write(data, to: handle)
        }

        func seekToEnd() throws -> UInt64 {
            try handle.seekToEnd()
        }

        func close() throws {
            try handle.close()
        }
    }
}

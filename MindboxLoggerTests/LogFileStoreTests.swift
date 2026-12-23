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

    @Test func firstWriteCreatesDirectoryAndFileWithLaunchLineFirst() throws {
        let launch = try Self.launch("first")
        let record = try Self.record(1)
        let store = makeStore(launch: launch)
        store.append(record)
        queue.sync {}
        let files = try directory.files()
        #expect(files.map(\.url.lastPathComponent) == ["app-1-1765792800000.jsonl"])
        #expect(try decodedLines(of: #require(files.first)) == [.launch(time: Self.launchTime, launch), .record(record)])
    }

    @Test func burstIsWrittenWithOneWrite() throws {
        let disk = DiskSpy()
        let store = makeStore(launch: try Self.launch("first"), openWriter: disk.open)
        let records = try (1...100).map { try Self.record($0) }
        queue.sync { records.forEach { store.append($0) } }
        queue.sync {}
        #expect(disk.writeCount == 1)
        #expect(try decodedLines(of: #require(directory.files().first)).count == 101)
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

    @Test func reusedFileCountsTheBytesAlreadyInItTowardTheLimit() throws {
        let file = try directory.create(sequence: 1, now: 1)
        try (Data(repeating: UInt8(ascii: "x"), count: 699) + Data("\n".utf8)).write(to: file.url)
        let store = makeStore(fileLimit: 1024, launch: try Self.launch("first"))
        store.append(try Self.record(1))
        queue.sync {}
        let files = try directory.files()
        #expect(files.map(\.sequence) == [1, 2])
        #expect(try Data(contentsOf: file.url).count == 1024)
    }

    @Test func quotaIsCheckedAtStartup() throws {
        let fullFile = Data(repeating: UInt8(ascii: "x"), count: 1023) + Data("\n".utf8)
        for sequence in 1...5 {
            try fullFile.write(to: directory.create(sequence: sequence, now: 1).url)
        }
        let store = makeStore(fileLimit: 1024, quota: 4096, launch: try Self.launch("first"))
        store.append(try Self.record(1))
        queue.sync {}
        #expect(try directory.files().map(\.sequence) == [2, 3, 4, 5, 6])
    }

    @Test func recordLargerThanTheLimitIsWrittenWhole() throws {
        let launch = try Self.launch("first")
        let store = makeStore(fileLimit: 1024, launch: launch)
        let large = try Self.record(1, size: 5 * 1024)
        let next = try Self.record(2)
        store.append(large)
        queue.sync {}
        store.append(next)
        queue.sync {}
        #expect(try directory.files().map { try decodedLines(of: $0) } == [
            [.launch(time: Self.launchTime, launch), .record(large)],
            [.launch(time: Self.launchTime, launch), .record(next)]
        ])
    }

    @Test func quotaHoldsAfterARecordLargerThanTheFileLimit() throws {
        let store = makeStore(fileLimit: 1024, quota: 6144, launch: try Self.launch("first"))
        let large = try Self.record(1, size: 5 * 1024)
        let records = try (2...9).map { try Self.record($0) }
        store.append(large)
        queue.sync {}
        queue.sync { records.forEach { store.append($0) } }
        queue.sync {}
        #expect(try directory.files().map(\.sequence) == [2, 3])
    }

    @Test func quotaDeletesOldestSequenceAndKeepsCurrent() throws {
        let store = makeStore(fileLimit: 1024, quota: 4096, launch: try Self.launch("first"))
        let records = try (1...202).map { try Self.record($0) }
        queue.sync { records.forEach { store.append($0) } }
        queue.sync {}
        let files = try directory.files()
        let newest = try decodedLines(of: #require(files.last))
        #expect(files.map(\.sequence) == [22, 23, 24, 25, 26])
        #expect(Array(newest.suffix(2)) == [.record(records[200]), .record(records[201])])
    }

    @Test func reopenReusesNewestFileBelowLimitAndAppendsLaunchLine() throws {
        let first = try Self.launch("first")
        let second = try Self.launch("second")
        let records = try (1...2).map { try Self.record($0) }
        makeStore(launch: first).append(records[0])
        queue.sync {}
        makeStore(launch: second).append(records[1])
        queue.sync {}
        let files = try directory.files()
        #expect(files.count == 1)
        #expect(try decodedLines(of: #require(files.first)) == [
            .launch(time: Self.launchTime, first), .record(records[0]),
            .launch(time: Self.launchTime, second), .record(records[1])
        ])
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

    @Test func sequenceGrowsFromTheLargestExistingNumber() throws {
        let fullFile = Data(repeating: UInt8(ascii: "x"), count: 1023) + Data("\n".utf8)
        for sequence in [3, 7] {
            try fullFile.write(to: directory.create(sequence: sequence, now: 9_999_999_999_999).url)
        }
        let launch = try Self.launch("first")
        let record = try Self.record(1)
        makeStore(fileLimit: 1024, launch: launch).append(record)
        queue.sync {}
        let files = try directory.files()
        #expect(files.map(\.sequence) == [3, 7, 8])
        #expect(try decodedLines(of: #require(files.last)) == [.launch(time: Self.launchTime, launch), .record(record)])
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
    }

    @Test func fileWhoseFirstWriteFailedStartsWithTheLaunchLineAndTheReportNamesTheStageAndTheUnderlyingError() throws {
        let disk = DiskSpy()
        disk.writeErrors = [NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: 5)])]
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, openWriter: disk.open)
        let records = try (1...2).map { try Self.record($0) }
        store.append(records[0])
        queue.sync {}
        store.append(records[1])
        queue.sync {}
        #expect(try decodedLines(of: #require(directory.files().first)) == [
            .launch(time: Self.launchTime, launch),
            .record(LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 1 lines: write NSCocoaErrorDomain 512 / NSPOSIXErrorDomain 5")),
            .record(records[1])
        ])
    }

    @Test func writeThatFailsMidChunkReportsOnlyTheLinesThatDidNotLandAndWritesTheLaunchLineOnce() throws {
        let disk = DiskSpy()
        disk.writeErrors = [Self.diskFull]
        disk.bytesLandedBeforeWriteError = 224 + 2 * 100
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, openWriter: disk.open)
        let records = try (1...5).map { try Self.record($0) }
        queue.sync { records[0...3].forEach { store.append($0) } }
        queue.sync {}
        store.append(records[4])
        queue.sync {}
        #expect(try decodedLines(of: #require(directory.files().first)) == [
            .launch(time: Self.launchTime, launch),
            .record(records[0]),
            .record(records[1]),
            nil,
            .record(LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 2 lines: write TestDisk 28")),
            .record(records[4])
        ])
        #expect(try store.read { try $0.window(from: Self.recordTime, to: Self.recordTime).lines } == [
            .launch(time: Self.launchTime, launch), .record(records[0]), .record(records[1]), .record(records[4])
        ])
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

    @Test func linesCutOnlyBeforeTheirLineFeedCountAsLandedAndAreNeitherWrittenNorReportedAgain() throws {
        let disk = DiskSpy()
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, openWriter: disk.open)
        let records = try (1...4).map { try Self.record($0) }
        let firstReport = LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 1 lines: write TestDisk 28")
        let secondReport = LogRecord(time: 1_765_792_800_000, level: .error, category: "loggerDatabase", message: "dropped 1 lines: write TestDisk 5")
        disk.writeErrors = [Self.diskFull]
        disk.bytesLandedBeforeWriteError = 224 - 1
        store.append(records[0])
        queue.sync {}
        disk.writeErrors = [NSError(domain: "TestDisk", code: 5)]
        disk.bytesLandedBeforeWriteError = 1 + LogLine.record(firstReport).encoded().count - 1
        store.append(records[1])
        queue.sync {}
        disk.writeErrors = [NSError(domain: "TestDisk", code: 4)]
        disk.bytesLandedBeforeWriteError = 1 + LogLine.record(secondReport).encoded().count + 100 - 1
        store.append(records[2])
        queue.sync {}
        store.append(records[3])
        queue.sync {}
        #expect(try decodedLines(of: #require(directory.files().first)) == [
            .launch(time: Self.launchTime, launch),
            .record(firstReport),
            .record(secondReport),
            .record(records[2]),
            .record(records[3])
        ])
    }

    @Test func openFailureIsRetriedAtMostOncePerSecond() throws {
        let disk = DiskSpy()
        disk.openError = NSError(domain: "TestOpen", code: 13)
        var currentTime = Self.clock
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, now: { currentTime }, openWriter: disk.open)
        let records = try (1...11).map { try Self.record($0) }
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
    }

    @Test func openFailureThatRecoveredDoesNotHoldBackLaterOpensWhenTheClockGoesBack() throws {
        let disk = DiskSpy()
        disk.openError = NSError(domain: "TestOpen", code: 13)
        var currentTime = Self.clock
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch, now: { currentTime }, openWriter: disk.open)
        let records = try (1...3).map { try Self.record($0) }
        store.append(records[0])
        queue.sync {}
        disk.openError = nil
        currentTime = Self.clock.addingTimeInterval(1)
        store.append(records[1])
        queue.sync {}
        currentTime = Self.clock
        store.deleteAll()
        store.append(records[2])
        queue.sync {}
        #expect(try decodedLines(of: #require(directory.files().first)) == [.launch(time: Self.launchTime, launch), .record(records[2])])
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

    @Test func directoryRemovedWhileRunningIsRecreatedAtTheNextWrite() throws {
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch)
        let records = try (1...3).map { try Self.record($0) }
        store.append(records[0])
        queue.sync {}
        try FileManager.default.removeItem(at: root)
        queue.sync { records[1...2].forEach { store.append($0) } }
        queue.sync {}
        let files = try directory.files()
        #expect(files.map(\.sequence) == [1])
        #expect(try decodedLines(of: #require(files.first)) == [
            .launch(time: Self.launchTime, launch), .record(records[1]), .record(records[2])
        ])
    }

    @Test func deleteAllRemovesEveryFileAndTheNextAppendStartsFromSequenceOne() throws {
        let launch = try Self.launch("first")
        let store = makeStore(fileLimit: 1024, launch: launch)
        let records = try (1...21).map { try Self.record($0) }
        queue.sync { records.prefix(20).forEach { store.append($0) } }
        store.deleteAll()
        #expect(try store.read { try $0.directory.files() } == [])
        store.append(records[20])
        queue.sync {}
        let files = try directory.files()
        #expect(files.map(\.sequence) == [1])
        #expect(try decodedLines(of: #require(files.first)) == [.launch(time: Self.launchTime, launch), .record(records[20])])
    }

    @Test func lineAppendedAfterDeleteAllSurvivesWhileTheDeleteWaitsInTheQueue() throws {
        let launch = try Self.launch("first")
        let store = makeStore(launch: launch)
        let records = try (1...2).map { try Self.record($0) }
        queue.sync {
            store.append(records[0])
            store.deleteAll()
            store.append(records[1])
        }
        queue.sync {}
        #expect(try directory.files().map { try decodedLines(of: $0) } == [[.launch(time: Self.launchTime, launch), .record(records[1])]])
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

    @Test func consoleLinesComeOutOnTheStoreQueueInAppendOrderOnlyForFlaggedRecords() throws {
        let store = makeStore(launch: try Self.launch("first"))
        let records = try (1...4).map { try Self.record($0) }
        let storeBusy = DispatchSemaphore(value: 0)
        queue.async { storeBusy.wait() }
        store.append(records[0], consoleSubsystem: "cloud.Mindbox")
        store.append(records[1])
        store.append(records[2], consoleSubsystem: "com.host.app")
        store.append(records[3], consoleSubsystem: "cloud.Mindbox")
        #expect(console.lines == [])
        storeBusy.signal()
        queue.sync {}
        #expect(console.lines == [
            .init(record: records[0], subsystem: "cloud.Mindbox"),
            .init(record: records[2], subsystem: "com.host.app"),
            .init(record: records[3], subsystem: "cloud.Mindbox")
        ])
    }

    @Test func consoleLinesGoOutWhenTheFileWriteFailsAndTheDropReportStaysOffTheConsole() throws {
        let disk = DiskSpy()
        disk.writeErrors = [Self.diskFull]
        let store = makeStore(launch: try Self.launch("first"), openWriter: disk.open)
        let records = try (1...2).map { try Self.record($0) }
        store.append(records[0], consoleSubsystem: "cloud.Mindbox")
        queue.sync {}
        store.append(records[1], consoleSubsystem: "cloud.Mindbox")
        queue.sync {}
        #expect(console.lines == [storeError("write TestDisk 28")] + records.map { .init(record: $0, subsystem: "cloud.Mindbox") })
    }

    @Test func consoleLinesGoOutForRecordsCutByDeleteAll() throws {
        let store = makeStore(launch: try Self.launch("first"))
        let records = try (1...2).map { try Self.record($0) }
        queue.sync {
            store.append(records[0], consoleSubsystem: "cloud.Mindbox")
            store.deleteAll()
            store.append(records[1], consoleSubsystem: "cloud.Mindbox")
        }
        queue.sync {}
        #expect(console.lines == records.map { .init(record: $0, subsystem: "cloud.Mindbox") })
    }

    @Test func everyFailedWriteAndOpenGoesToTheConsoleWithItsCodesEvenWhenTheReasonRepeats() throws {
        let disk = DiskSpy()
        var currentTime = Self.clock
        disk.writeErrors = [Self.diskFull, Self.diskFull]
        let store = makeStore(launch: try Self.launch("first"), now: { currentTime }, openWriter: disk.open)
        let records = try (1...3).map { try Self.record($0) }
        for record in records.prefix(2) {
            store.append(record)
            queue.sync {}
        }
        disk.openError = NSError(domain: NSCocoaErrorDomain, code: 256, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: 24)])
        currentTime = Self.clock.addingTimeInterval(1)
        store.append(records[2])
        queue.sync {}
        #expect(console.lines == [
            storeError("write TestDisk 28"),
            storeError("write TestDisk 28"),
            storeError("open NSCocoaErrorDomain 256 / NSPOSIXErrorDomain 24", time: 1_765_792_801_000)
        ])
    }

    @Test func fileThatCannotBeRemovedByTheQuotaOrByDeleteAllIsNamedOnTheConsole() throws {
        let locked = try directory.create(sequence: 1, now: 1)
        try (Data(repeating: UInt8(ascii: "x"), count: 1023) + Data("\n".utf8)).write(to: locked.url)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.url.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.url.path) }
        let store = makeStore(fileLimit: 1024, quota: 1000, launch: try Self.launch("first"))
        store.append(try Self.record(1))
        queue.sync {}
        store.deleteAll()
        queue.sync {}
        #expect(console.lines == [
            storeError("remove app-1-1.jsonl NSCocoaErrorDomain 513 / NSPOSIXErrorDomain 1"),
            storeError("remove all NSCocoaErrorDomain 513 / NSPOSIXErrorDomain 1")
        ])
    }

    @Test(arguments: [(LogLevel.debug, 1), (.error, 1), (.fault, 0), (.none, 0)])
    func storageErrorObeysTheConsoleLevelTheHostSet(level: LogLevel, lines: Int) throws {
        let disk = DiskSpy()
        disk.writeErrors = [Self.diskFull]
        let store = makeStore(launch: try Self.launch("first"), consoleLevel: level, openWriter: disk.open)
        store.append(try Self.record(1))
        queue.sync {}
        #expect(console.lines.count == lines)
    }

    private func makeStore(
        fileLimit: Int = 1_048_576,
        quota: Int = 10_485_760,
        pendingLimit: Int = 8_388_608,
        messageLimit: Int = 524_288,
        launch: LaunchContext,
        consoleLevel: LogLevel = .error,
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
            consoleLevel: { consoleLevel },
            now: now,
            openWriter: openWriter
        )
    }

    private func storeError(_ message: String, time: Int64 = LogFileStoreTests.launchTime) -> RecordingLogConsole.Line {
        .init(
            record: LogRecord(time: time, level: .error, category: "loggerDatabase", message: "Log store error: \(message)"),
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

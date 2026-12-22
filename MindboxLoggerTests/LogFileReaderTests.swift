import Testing
import Foundation
@testable import MindboxLogger

@Suite("Log file reader: window, order, launch lines", .tags(.storage))
final class LogFileReaderTests {

    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LogFileReaderTests-\(UUID().uuidString)", isDirectory: true)

    private var directory: LogFileDirectory {
        LogFileDirectory(url: root)
    }

    private var reader: LogFileReader {
        LogFileReader(directory: directory)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func windowBoundsAreInclusive() throws {
        let records = [100, 200, 300].map { LogLine.record(Self.record(at: $0)) }
        try writeFile(1, records)
        #expect(try reader.window(from: 100, to: 200).lines == [records[0], records[1]])
    }

    @Test func recordsWithEqualTimeKeepWriteOrder() throws {
        let records = (1...5).map { LogLine.record(Self.record(at: 7, message: "r\($0)")) }
        try writeFile(1, Array(records.prefix(3)))
        try writeFile(2, Array(records.suffix(2)))
        #expect(try reader.window(from: 7, to: 7).lines == records)
    }

    @Test func recordsOutOfOrderAcrossFilesAreSortedByTime() throws {
        let later = LogLine.record(Self.record(at: 50))
        let earlier = LogLine.record(Self.record(at: 10))
        try writeFile(1, [later])
        try writeFile(2, [earlier])
        #expect(try reader.window(from: 0, to: 100).lines == [earlier, later])
    }

    @Test func tornAndForeignLinesAreSkipped() throws {
        let records = [200, 300].map { LogLine.record(Self.record(at: $0)) }
        let torn = Data("{\"time\":100,\"level\":\"info\",\"categ".utf8)
        try write(records[0].encoded() + Data("\nnot json\n".utf8) + records[1].encoded() + torn, toFile: 1)
        let window = try reader.window(from: 150, to: 1000)
        #expect(window.lines == records)
        #expect(window.firstLogTime == 200)
    }

    @Test(arguments: [
        #","level":"debug","category":"network","message":"{\"a\":\"b\"}"#,
        #","level":"debug","category":"network","message":"}"#,
        #","level":"debug","category":"network","message":"{\"a\":1}"#,
        #","launch":{"format":1,"id":"a","process":"app","sdk":"2.18.0","bundle":"b","app":"1.0 (1)","os":"26.0.0","model":"m"}"#
    ])
    func tornLineEndingInABraceIsNeitherTheFirstNorTheLastRecord(tornTail: String) throws {
        let records = [10, 20].map { LogLine.record(Self.record(at: $0)) }
        let torn = { (time: Int64) in Data("{\"time\":\(time)\(tornTail)\n".utf8) }
        try write(torn(5) + records[0].encoded() + records[1].encoded() + torn(30), toFile: 1)
        let window = try reader.window(from: 0, to: 0)
        #expect(window.firstLogTime == 10)
        #expect(window.lastLogTime == 20)
    }

    @Test(arguments: [
        #","level":"debug","category":"network","message":"{\"a\":{\"b\":\"c\"}}"#,
        #","launch":{"format":1,"id":"b","process":"app","sdk":"2.18.0","bundle":"b","app":"1.0 (1)","os":"26.0.0","model":"m"}"#
    ])
    func tornLineBeforeFromDoesNotReplaceTheCoveringLaunchLine(tornTail: String) throws {
        let launch = LogLine.launch(time: 10, Self.context("a"))
        let records = [10, 30].map { LogLine.record(Self.record(at: $0)) }
        let torn = Data("{\"time\":20\(tornTail)\n".utf8)
        try write(launch.encoded() + records[0].encoded() + torn + records[1].encoded(), toFile: 1)
        #expect(try reader.window(from: 25, to: 40).lines == [launch, records[1]])
    }

    @Test func firstAndLastCoverAllFilesNotOnlyTheWindow() throws {
        let launch = LogLine.launch(time: 5, Self.context("a"))
        let records = [10, 20, 30, 40].map { Self.record(at: $0) }
        try writeFile(1, [launch, .record(records[0]), .record(records[1])])
        try writeFile(2, [launch, .record(records[2]), .record(records[3])])
        let window = try reader.window(from: 20, to: 30)
        #expect(window.firstLogTime == 10)
        #expect(window.lastLogTime == 40)
    }

    @Test func coveringLaunchLineComesFirstEvenWhenItIsBeforeFrom() throws {
        let early = LogLine.record(Self.record(at: 5))
        let launches = [10, 90].map { LogLine.launch(time: $0, Self.context("l\($0)")) }
        let records = [100, 110].map { LogLine.record(Self.record(at: $0)) }
        try writeFile(1, [early] + launches + records)
        #expect(try reader.window(from: 95, to: 200).lines == [launches[1]] + records)
        #expect(try reader.window(from: 5, to: 200).lines == [early] + launches + records)
    }

    @Test func launchLinesInsideTheWindowStayInTimeOrder() throws {
        let launches = [10, 50, 150].map { LogLine.launch(time: $0, Self.context("l\($0)")) }
        let records = [20, 100, 160].map { LogLine.record(Self.record(at: $0)) }
        try writeFile(1, [launches[0], records[0], launches[1], records[1]])
        try writeFile(2, [launches[2], records[2]])
        #expect(try reader.window(from: 15, to: 200).lines == [launches[0], records[0], launches[1], records[1], launches[2], records[2]])
    }

    @Test func launchLineRepeatedAcrossRotatedFilesAppearsOnce() throws {
        let launch = LogLine.launch(time: 10, Self.context("a"))
        let records = [10, 20, 30, 40, 50, 60].map { LogLine.record(Self.record(at: $0)) }
        try writeFile(1, [launch, records[0], records[1]])
        try writeFile(2, [launch, records[2], records[3]])
        try writeFile(3, [launch, records[4], records[5]])
        #expect(try reader.window(from: 0, to: 100).lines == [launch] + records)
        #expect(try reader.window(from: 10, to: 100).lines == [launch] + records)
        #expect(try reader.window(from: 50, to: 100).lines == [launch, records[4], records[5]])
    }

    @Test func emptyDirectoryGivesEmptyWindow() throws {
        let window = try reader.window(from: 0, to: .max)
        #expect(window.lines.isEmpty)
        #expect(window.firstLogTime == nil)
        #expect(window.lastLogTime == nil)
        _ = try directory.create(sequence: 1, now: 1)
        #expect(try reader.window(from: 0, to: .max).lines.isEmpty)
    }

    @Test("A folder or a file that cannot be read is an error that names it, not a shorter log", arguments: [
        ("", "list NSCocoaErrorDomain 257 / NSPOSIXErrorDomain 13"),
        ("app-1-1.jsonl", "read app-1-1.jsonl NSCocoaErrorDomain 257 / NSPOSIXErrorDomain 13")
    ])
    func readFailureIsThrown(unreadable name: String, reason: String) throws {
        try writeFile(1, [.record(Self.record(at: 10))])
        try writeFile(2, [.record(Self.record(at: 20))])
        let path = root.appendingPathComponent(name).path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
        #expect(throws: LogReadFailure(errorDescription: reason)) {
            try reader.window(from: 0, to: 100)
        }
    }

    @Test func fileThatIsGoneByTheTimeItIsReadIsSkipped() throws {
        let record = LogLine.record(Self.record(at: 20))
        try writeFile(2, [record])
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("app-1-1.jsonl"),
            withDestinationURL: root.appendingPathComponent("gone")
        )
        #expect(try reader.window(from: 0, to: 100).lines == [record])
    }

    @Test(arguments: [0, 2_000, 9_000, 1_000_000])
    func windowWithAByteLimitEqualsTheWholeWindowSortedThenCutToTheLimit(byteLimit: Int) throws {
        let files = Self.shuffledLog()
        for (sequence, lines) in files.enumerated() {
            try writeFile(sequence + 1, lines)
        }
        let whole = Self.wholeWindowSortedThenCut(files, from: 1_000, to: 2_000, byteLimit: .max)
        let cut = Self.wholeWindowSortedThenCut(files, from: 1_000, to: 2_000, byteLimit: byteLimit)
        let window = try reader.window(from: 1_000, to: 2_000, byteLimit: byteLimit)
        #expect(try reader.window(from: 1_000, to: 2_000).lines == whole.lines)
        #expect(window.lines == cut.lines)
        #expect(window.isTruncated == cut.isTruncated)
    }

    @Test(arguments: [(0, 8, false), (1, 7, true)])
    func windowOfExactlyTheLimitIsKeptWholeAndOneByteMoreCutsTheLastLine(lastLineExtraBytes: Int, keptLines: Int, isTruncated: Bool) throws {
        let prefixBytes = "1970-01-01T00:00:00.010Z | info | general | ".utf8.count
        let records = (1...8).map { index in
            LogLine.record(Self.record(at: Int64(index * 10), message: String(repeating: "x", count: 100_000 - prefixBytes + (index == 8 ? lastLineExtraBytes : 0))))
        }
        try writeFile(1, records)
        let window = try reader.window(from: 0, to: 100, byteLimit: 800_000)
        #expect(window.lines == Array(records.prefix(keptLines)))
        #expect(window.isTruncated == isTruncated)
    }

    @Test func lineOrderedAfterACutLineStaysOutEvenWhenItFitsTheBytesLeft() throws {
        let records = [(10, 56), (20, 56), (30, 156)].map { LogLine.record(Self.record(at: Int64($0.0), message: String(repeating: "x", count: $0.1))) }
        let smallLater = LogLine.record(Self.record(at: 40, message: "small!"))
        try writeFile(1, records)
        try writeFile(2, [smallLater])
        let window = try reader.window(from: 0, to: 100, byteLimit: 250)
        #expect(window.lines == [records[0], records[1]])
        #expect(window.isTruncated)
    }

    @Test func windowWithoutRecordsHasNoLinesAndIsNotTruncatedEvenWhenItsLaunchLinesExceedTheLimit() throws {
        let launches = [10, 20, 30].map { LogLine.launch(time: $0, Self.context("l\($0)")) }
        try writeFile(1, launches + [.record(Self.record(at: 50))])
        let window = try reader.window(from: 15, to: 40, byteLimit: 100)
        #expect(window.lines.isEmpty)
        #expect(!window.isTruncated)
        #expect(try reader.window(from: 15, to: 40).lines.isEmpty)
    }

    @Test func recordCutByTheLimitStillMakesTheWindowExportItsLaunchLine() throws {
        let launch = LogLine.launch(time: 10, Self.context("a"))
        try writeFile(1, [launch, .record(Self.record(at: 20, message: String(repeating: "x", count: 200)))])
        let window = try reader.window(from: 15, to: 30, byteLimit: 100)
        #expect(window.lines == [launch])
        #expect(window.isTruncated)
    }

    private func writeFile(_ sequence: Int, _ lines: [LogLine]) throws {
        try write(lines.reduce(into: Data()) { $0.append($1.encoded()) }, toFile: sequence)
    }

    private func write(_ content: Data, toFile sequence: Int) throws {
        try content.write(to: directory.create(sequence: sequence, now: 1).url)
    }

    private static func record(at time: Int64, message: String = "m") -> LogRecord {
        LogRecord(time: time, level: .info, category: "general", message: message)
    }

    private static func context(_ id: String) -> LaunchContext {
        LaunchContext(id: id, sdk: "2.18.0", bundle: "b", app: "1.0 (1)", os: "26.0.0", model: "iPhone13,2")
    }

    private static func shuffledLog() -> [[LogLine]] {
        var random = SplitMix64(seed: 727)
        let launches = [100, 400, 1_000, 1_300, 1_700, 2_500].map { LogLine.launch(time: Int64($0), context("l\($0)")) }
        let messages = ["plain", "строка журнала", "🚀 запуск", "日本語のメッセージ", String(repeating: "é", count: 40)]
        var files: [[LogLine]] = []
        for file in 0..<6 {
            var lines = [launches[Int.random(in: 0..<launches.count, using: &random)]]
            for line in 0..<40 {
                if Int.random(in: 0..<10, using: &random) == 0 {
                    lines.append(launches[Int.random(in: 0..<launches.count, using: &random)])
                }
                let time = Int64(Int.random(in: 0...24, using: &random) * 100)
                let message = "\(messages[Int.random(in: 0..<messages.count, using: &random)]) \(file).\(line)"
                lines.append(.record(record(at: time, message: message)))
            }
            files.append(lines)
        }
        files[files.count - 1].append(launches[2])
        return files
    }

    private static func wholeWindowSortedThenCut(_ files: [[LogLine]], from: Int64, to: Int64, byteLimit: Int) -> (lines: [LogLine], isTruncated: Bool) {
        let indexed = Array(files.joined().enumerated())
        let covering = indexed
            .filter { $0.element.launchID != nil && $0.element.time <= from }
            .max { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }?
            .element
        var shownLaunches = Set(covering?.launchID.map { [$0] } ?? [])
        let inWindow = indexed
            .filter { from <= $0.element.time && $0.element.time <= to }
            .filter { $0.element.launchID.map { shownLaunches.insert($0).inserted } ?? true }
            .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
            .map(\.element)
        guard inWindow.contains(where: { $0.launchID == nil }) else {
            return ([], false)
        }
        var kept: [LogLine] = []
        var bytes = 0
        for line in (covering.map { [$0] } ?? []) + inWindow {
            bytes += line.exportLine.utf8.count
            guard bytes <= byteLimit else {
                return (kept, true)
            }
            kept.append(line)
        }
        return (kept, false)
    }
}

private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

private extension LogLine {
    var time: Int64 {
        switch self {
        case let .record(record):
            return record.time
        case let .launch(time, _):
            return time
        }
    }

    var launchID: String? {
        guard case let .launch(_, context) = self else {
            return nil
        }
        return context.id
    }
}

import Testing
import Foundation
@testable import MindboxLogger

@Suite("Log record format: encode, decode, export line", .tags(.storage))
struct LogRecordTests {

    @Test func recordEncodesWithTimeFirstAndOneTrailingNewline() {
        let line = LogLine.record(LogRecord(time: 1765792800123, level: .info, category: "delivery", message: "текст"))
        #expect(String(decoding: line.encoded(), as: UTF8.self)
            == "{\"time\":1765792800123,\"level\":\"info\",\"category\":\"delivery\",\"message\":\"текст\"}\n")
    }

    @Test(arguments: ["line\nbreak", "quote \" and \\ slash", "tab\tand \u{01}", "emoji 🪲", "", String(decoding: [UInt8](0...0x1F), as: UTF8.self)])
    func messageSurvivesEncodeAndDecode(message: String) throws {
        let line = LogLine.record(LogRecord(time: 1, level: .error, category: "network", message: message))
        let data = line.encoded()
        #expect(data.filter { $0 == 0x0A }.count == 1)
        #expect(data.dropLast().withUnsafeBytes { LogLine.decode($0) } == line)
        let object = try #require(try JSONSerialization.jsonObject(with: data.dropLast()) as? [String: Any])
        #expect(object["message"] as? String == message)
    }

    @Test func timeAndKindOfACompleteLineAreReadWithoutParsing() {
        let record = LogLine.record(LogRecord(time: 1765792800123, level: .info, category: "general", message: "{}"))
        let launch = LogLine.launch(time: 1765792800124, LaunchContext(id: "A", sdk: "2.18.0", bundle: "b", app: "1.0 (1)", os: "26.0.0", model: "{}"))
        let recordPeek = record.encoded().dropLast().withUnsafeBytes { LogLine.peek($0) }
        let launchPeek = launch.encoded().dropLast().withUnsafeBytes { LogLine.peek($0) }
        #expect(recordPeek?.time == 1765792800123)
        #expect(recordPeek?.isLaunch == false)
        #expect(launchPeek?.time == 1765792800124)
        #expect(launchPeek?.isLaunch == true)
    }

    @Test func lineInAnotherKeyOrderDecodesThroughTheFullParser() {
        let data = Data("{\"message\":\"m\",\"extra\":1,\"time\":5}".utf8)
        #expect(data.withUnsafeBytes { LogLine.decode($0) }
            == .record(LogRecord(time: 5, level: .debug, category: "general", message: "m")))
    }

    @Test func escapedSurrogatePairInTheRecordLayoutDecodesToTheEmoji() {
        let data = Data("{\"time\":1,\"level\":\"info\",\"category\":\"network\",\"message\":\"\\uD83E\\uDEB2\"}".utf8)
        #expect(data.withUnsafeBytes { LogLine.decode($0) }
            == .record(LogRecord(time: 1, level: .info, category: "network", message: "🪲")))
    }

    @Test(arguments: ["", "{\"time\":", "{\"time\":12,\"level\":\"info\",\"categ", "{\"time\":99999999999999999999,", "not json"])
    func tornLineDecodesToNil(text: String) {
        #expect(Data(text.utf8).withUnsafeBytes { LogLine.decode($0) } == nil)
    }

    @Test func launchLineRoundTripsAndExports() {
        let context = LaunchContext(id: "A", sdk: "2.18.0", bundle: "b", app: "11.17.0 (18888)", os: "26.0.0", model: "iPhone13,2")
        let line = LogLine.launch(time: 1765792800000, context)
        #expect(line.encoded().dropLast().withUnsafeBytes { LogLine.decode($0) } == line)
        #expect(line.exportLine == "2025-12-15T10:00:00.000Z | launch | sdk 2.18.0, app 11.17.0 (18888), iOS 26.0.0, iPhone13,2")
    }

    @Test func launchLineEncodesTheSpecLayoutWithTimeFirst() {
        let context = LaunchContext(id: "A", sdk: "2.18.0", bundle: "b", app: "11.17.0 (18888)", os: "26.0.0", model: "iPhone13,2")
        #expect(String(decoding: LogLine.launch(time: 1765792800000, context).encoded(), as: UTF8.self)
            == "{\"time\":1765792800000,\"launch\":{\"format\":1,\"id\":\"A\",\"process\":\"app\",\"sdk\":\"2.18.0\",\"bundle\":\"b\","
            + "\"app\":\"11.17.0 (18888)\",\"os\":\"26.0.0\",\"model\":\"iPhone13,2\"}}\n")
    }

    @Test func currentLaunchContextGetsAFreshIdPerCallAndFillsTheSystemFields() {
        let first = LaunchContext.current()
        let second = LaunchContext.current()
        #expect(UUID(uuidString: first.id) != nil)
        #expect(first.id != second.id)
        #expect(!first.model.isEmpty)
        #expect(first.os.split(separator: ".").count == 3)
    }

    @Test func recordExportLineCarriesMillisecondsLevelAndCategory() {
        let line = LogLine.record(LogRecord(time: 1765792801123, level: .info, category: "delivery", message: "текст"))
        #expect(line.exportLine == "2025-12-15T10:00:01.123Z | info | delivery | текст")
    }

    @Test(arguments: [(Int64(-500), "1969-12-31T23:59:59.500Z"), (-1000, "1969-12-31T23:59:59.000Z")])
    func exportTimeBeforeTheEpochCountsMillisecondsUpFromTheEarlierSecond(time: Int64, expected: String) {
        let record = LogLine.record(LogRecord(time: time, level: .info, category: "general", message: "m"))
        let launch = LogLine.launch(time: time, LaunchContext(id: "A", sdk: "2.18.0", bundle: "b", app: "1.0 (1)", os: "26.0.0", model: "iPhone13,2"))
        #expect(record.exportLine == "\(expected) | info | general | m")
        #expect(launch.exportLine == "\(expected) | launch | sdk 2.18.0, app 1.0 (1), iOS 26.0.0, iPhone13,2")
    }

    @Test(arguments: [(Double.nan, Int64(0)), (.infinity, .max), (-.infinity, .min), (1e300, .max), (-1e300, .min)])
    func timeOfADateOutsideInt64MillisecondsIsClampedInsteadOfTrapping(seconds: Double, expected: Int64) {
        #expect(LogRecord.time(of: Date(timeIntervalSince1970: seconds)) == expected)
    }
}

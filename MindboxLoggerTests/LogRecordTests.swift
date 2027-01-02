import Testing
import Foundation
@testable import MindboxLogger

@Suite("Log record format: encode, decode", .tags(.storage))
struct LogRecordTests {

    @Test(arguments: ["line\nbreak", "quote \" and \\ slash", "tab\tand \u{01}", "emoji 🪲", "", String(decoding: [UInt8](0...0x1F), as: UTF8.self)])
    func messageSurvivesEncodeAndDecode(message: String) throws {
        let line = LogLine.record(LogRecord(time: 1, level: .error, category: "network", message: message))
        let data = line.encoded()
        #expect(data.filter { $0 == 0x0A }.count == 1)
        #expect(data.dropLast().withUnsafeBytes { LogLine.decode($0) } == line)
        let object = try #require(try JSONSerialization.jsonObject(with: data.dropLast()) as? [String: Any])
        #expect(object["message"] as? String == message)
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

    @Test func currentLaunchContextGetsAFreshIdPerCallAndFillsTheSystemFields() {
        let first = LaunchContext.current()
        let second = LaunchContext.current()
        #expect(UUID(uuidString: first.id) != nil)
        #expect(first.id != second.id)
        #expect(!first.model.isEmpty)
        #expect(first.os.split(separator: ".").count == 3)
    }
}

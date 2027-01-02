//
//  SDKLogManagerTests.swift
//  MindboxTests
//
//  Copyright © 2023 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox
@_spi(Internal) @testable import MindboxLogger

@Suite("Answer to a request for logs")
struct SDKLogManagerTests {
    private static let start = Date(timeIntervalSince1970: 1_790_762_400)
    private static let end = start.addingTimeInterval(60)

    @Test("The answer says what was found for the period, and where the logs are when it is empty", arguments: [
        (export(lines: ["a line"]), "OK"),
        (export(first: start, last: start.addingTimeInterval(30), lines: ["a line"]), "OK"),
        (export(first: start.addingTimeInterval(-60), last: end.addingTimeInterval(60)), "No data found"),
        (export(), "No data found"),
        (export(dropReport: "dropped 2 lines"), "No data found"),
        (export(first: end.addingTimeInterval(1)), "No data found. The elder log has date: 2026-09-30T10:01:01Z"),
        (export(last: start.addingTimeInterval(-1)), "No data found. The latest log has date: 2026-09-30T09:59:59Z"),
        (export(lines: ["a line"], isTruncated: true), "The requested log size is too large"),
        (export(isTruncated: true), "The requested log size is too large")
    ])
    func statusSaysWhatWasFound(export: LogExport, status: String) {
        #expect(answer(with: export).status == status)
    }

    @Test("The answer ends with how many lines could not be written")
    func answerTellsWhichLinesAreLost() {
        let export = Self.export(lines: ["a line"], dropReport: "dropped 2 lines")

        #expect(answer(with: export).content == ["a line", "dropped 2 lines"])
    }

    private func answer(with export: LogExport) -> SDKLogsRequest {
        TestConfiguration.configure()
        let manager = SDKLogsManager(
            persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
            eventRepository: DI.injectOrFail(EventRepository.self)
        )
        return manager.getBody(export, from: Self.start, to: Self.end, requestID: "1")
    }

    private static func export(
        first: Date? = nil,
        last: Date? = nil,
        lines: [String] = [],
        isTruncated: Bool = false,
        dropReport: String? = nil
    ) -> LogExport {
        LogExport(firstLogTime: first, lastLogTime: last, lines: lines, isTruncated: isTruncated, dropReport: dropReport)
    }
}

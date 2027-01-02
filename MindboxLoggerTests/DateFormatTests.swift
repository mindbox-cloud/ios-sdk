//
//  DateFormatTests.swift
//  MindboxLoggerTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import MindboxLogger

@Suite("Dates the SDK reads and writes as text", .tags(.dateFormatting))
struct DateFormatTests {
    @Test("A date is written in UTC")
    func dateIsWrittenInUTC() {
        #expect(Date(timeIntervalSince1970: 1_747_017_155).toString(withFormat: .utc) == "2025-05-12T02:32:35Z")
    }

    @Test("A date is read in UTC, with or without Z, and milliseconds only by the format that has them", arguments: [
        ("2025-05-12T02:32:35Z", DateFormat.utc, 1_747_017_155),
        ("2025-05-12T02:32:35", .utc, 1_747_017_155),
        ("2025-05-12T02:32:35.500Z", .utc, nil),
        ("2025-05-12T02:32:35.500Z", .utcWithMillis, 1_747_017_155.5),
        ("yesterday", .utc, nil)
    ] as [(String, DateFormat, TimeInterval?)])
    func dateIsRead(text: String, format: DateFormat, time: TimeInterval?) {
        #expect(text.toDate(withFormat: format)?.timeIntervalSince1970 == time)
    }
}

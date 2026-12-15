//
//  LogPrimitivesTests.swift
//  MindboxLoggerTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@testable import MindboxLogger

@Suite("Log primitives: category, level, writer, message", .tags(.loggingAPI))
struct LogPrimitivesTests {

    @Test("LogLevel raw values and ordering")
    func logLevel() {
        #expect(LogLevel.allCases.count == 6)
        #expect(LogLevel.debug.rawValue == 0)
        #expect(LogLevel.none.rawValue == 5)

        #expect(LogLevel.debug < LogLevel.error)
        #expect(LogLevel.fault < LogLevel.none)
        #expect(!(LogLevel.error < LogLevel.debug))
    }

    @Test("OSLogWriter.writeMessage maps every level to an OSLogType without trapping")
    func osLogWriter() {
        let writer = OSLogWriter(subsystem: "cloud.Mindbox.UnitTest", category: "Test")
        for level in LogLevel.allCases {
            writer.writeMessage("message at \(level)", logLevel: level)
        }
    }

    @Test("The console keeps one writer per subsystem and category instead of a new one per line")
    func writerForTheSameSubsystemAndCategoryIsReused() {
        let console = OSLogConsole()
        let writer = console.writer(subsystem: "cloud.Mindbox.UnitTest", category: "network")
        #expect(console.writer(subsystem: "cloud.Mindbox.UnitTest", category: "network") === writer)
        #expect(console.writer(subsystem: "cloud.Mindbox.UnitTest", category: "general") !== writer)
        #expect(console.writer(subsystem: "cloud.Mindbox.Other", category: "network") !== writer)
    }

    @Test("The console drops its writers when a 65th subsystem and category arrives, so host subsystems cannot grow it without bound")
    func consoleDropsItsWritersPastSixtyFour() {
        let console = OSLogConsole()
        let writer = console.writer(subsystem: "cloud.Mindbox.UnitTest", category: "network")
        (1..<64).forEach { _ = console.writer(subsystem: "host.subsystem.\($0)", category: "network") }
        #expect(console.writer(subsystem: "cloud.Mindbox.UnitTest", category: "network") === writer)
        _ = console.writer(subsystem: "host.subsystem.64", category: "network")
        #expect(console.writer(subsystem: "cloud.Mindbox.UnitTest", category: "network") !== writer)
    }

    @Test("LogMessage.description prefixes the UTC timestamp")
    func logMessageDescription() {
        let date = Date(timeIntervalSince1970: 1_747_017_155)
        let message = LogMessage(timestamp: date, message: "payload")
        #expect(message.description == "2025-05-12T02:32:35Z | payload")
    }
}

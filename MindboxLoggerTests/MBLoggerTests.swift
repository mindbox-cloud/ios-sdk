//
//  MBLoggerTests.swift
//  MindboxLoggerTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@testable import MindboxLogger

@Suite("MBLogger: the store and console paths", .tags(.loggingAPI))
struct MBLoggerTests {

    private static let date = Date(timeIntervalSince1970: 1_765_792_800.25)

    @Test("Only a line at or above logLevel reaches the console, under the caller's subsystem and without holding the caller")
    func onlyLinesAtOrAboveTheLogLevelReachTheConsole() {
        let isolated = IsolatedMBLogStore()
        let logger = MBLogger(store: isolated.store)
        logger.logLevel = .error
        isolated.queue.suspend()
        logger.log(level: .default, message: "below", date: Self.date, category: .network, subsystem: "com.host.app")
        logger.log(level: .error, message: "at the level", date: Self.date, category: .network, subsystem: "com.host.app")
        #expect(isolated.console.lines.isEmpty)
        isolated.queue.resume()
        isolated.queue.sync {}
        #expect(isolated.console.lines == [
            .init(record: LogRecord(time: 1_765_792_800_250, level: .error, category: "network", message: "at the level"), subsystem: "com.host.app")
        ])
    }

    @Test("A storage error reaches the console even when logLevel is none")
    func storageErrorReachesTheConsoleEvenWhenLogLevelIsNone() throws {
        let isolated = IsolatedMBLogStore()
        try Data().write(to: isolated.directory.url.deletingLastPathComponent())
        let logger = MBLogger(store: isolated.store)
        logger.logLevel = .none
        logger.log(level: .error, message: "lost", date: Self.date, category: .network, subsystem: "com.host.app")
        isolated.queue.sync {}
        #expect(isolated.console.lines.map { $0.record.message.hasPrefix("Log store error: open ") } == [true])
    }
}

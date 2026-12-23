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

    @Test("Public log entry point runs without trapping")
    func publicLogDoesNotTrap() {
        MBLogger.shared.log(level: .debug, message: "public entry point")
    }

    @Test("A line below the console threshold is still stored")
    func messageBelowTheConsoleThresholdIsStillStored() throws {
        let isolated = IsolatedMBLogStore()
        let logger = MBLogger(store: isolated.store)
        logger.logLevel = .fault
        logger.log(level: .debug, message: "quiet", date: Self.date, category: .network, subsystem: "cloud.Mindbox")
        #expect(try isolated.store.readWindow(from: Self.date, to: Self.date).lines == [
            .launch(time: 1_765_792_800_250, IsolatedMBLogStore.launch),
            .record(LogRecord(time: 1_765_792_800_250, level: .debug, category: "network", message: "quiet"))
        ])
    }

    @Test("Only a line at or above logLevel reaches the console, under the caller's subsystem")
    func onlyLinesAtOrAboveTheLogLevelReachTheConsole() {
        let isolated = IsolatedMBLogStore()
        let logger = MBLogger(store: isolated.store)
        logger.logLevel = .error
        logger.log(level: .default, message: "below", date: Self.date, category: .network, subsystem: "com.host.app")
        logger.log(level: .error, message: "at the level", date: Self.date, category: .network, subsystem: "com.host.app")
        isolated.queue.sync {}
        #expect(isolated.console.lines == [
            .init(record: LogRecord(time: 1_765_792_800_250, level: .error, category: "network", message: "at the level"), subsystem: "com.host.app")
        ])
    }

    @Test("A storage error reaches the console only while logLevel lets errors through", arguments: [(LogLevel.debug, 1), (.error, 1), (.fault, 0), (.none, 0)])
    func storageErrorReachesTheConsoleOnlyWhileLogLevelLetsErrorsThrough(level: LogLevel, errorLines: Int) throws {
        let isolated = IsolatedMBLogStore()
        try Data().write(to: isolated.directory.url.deletingLastPathComponent())
        let logger = MBLogger(store: isolated.store)
        logger.logLevel = level
        logger.log(level: .debug, message: "lost", date: Self.date, category: .network, subsystem: "com.host.app")
        isolated.queue.sync {}
        #expect(isolated.console.lines.filter { $0.record.message.hasPrefix("Log store error: open ") }.count == errorLines)
    }
}

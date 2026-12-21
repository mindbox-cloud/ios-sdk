//
//  MBLoggerTests.swift
//  MindboxLoggerTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@testable import MindboxLogger

// `MBLogger.shared.logLevel` is process-global and unsynchronized: read it, never set it; suites run in parallel.
@Suite("MBLogger: the store and console paths", .tags(.loggingAPI))
struct MBLoggerTests {

    private static let date = Date(timeIntervalSince1970: 1_765_792_800.25)

    @Test("Internal log at/above threshold runs the full write path without trapping")
    func internalLogAtThresholdDoesNotTrap() {
        let level = MBLogger.shared.logLevel
        MBLogger.shared.log(level: level, message: "passes threshold",
                            date: Date(), category: .general, subsystem: "cloud.Mindbox")
    }

    @Test("Internal log below threshold short-circuits without trapping")
    func internalLogBelowThresholdDoesNotTrap() {
        let level = MBLogger.shared.logLevel
        guard level > .debug else { return }
        MBLogger.shared.log(level: .debug, message: "below threshold",
                            date: Date(), category: .general, subsystem: "cloud.Mindbox")
    }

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
}

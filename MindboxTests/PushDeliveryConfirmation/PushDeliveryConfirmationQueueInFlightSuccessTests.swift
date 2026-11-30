//
//  PushDeliveryConfirmationQueueInFlightSuccessTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox
#if SWIFT_PACKAGE
@_spi(Internal)
import MindboxShared
#endif

@Suite("Push delivery confirmation queue: extension success during a request")
struct PushDeliveryConfirmationQueueInFlightSuccessTests {
    private let folder: QueueTestFolder
    private let clock = QueueTestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
    private let base: Int64 = 1_800_000_000_000

    init() throws {
        folder = try QueueTestFolder()
    }

    private func nextPause(
        series: [Int],
        held: Int,
        markerOffset: Int64?
    ) async throws -> TimeInterval? {
        try folder.write("a", receivedAt: base - 1000)
        let sender = QueueTestSender(replies: series.map { .status($0) } + [.hold])
        let queue = makeTestQueue(folder: folder, sender: sender, clock: clock)
        await queue.enableAndWait()
        await clock.waitForSleeps(1)
        for count in series.indices.dropFirst() {
            await queue.passAtNextAttempt(clock: clock)
            await clock.waitForSleeps(count + 1)
        }
        let pass = Task { await queue.passAtNextAttempt(clock: clock) }
        await sender.waitForCalls(series.count + 1)
        if let markerOffset {
            try folder.writeLastSuccess(queueTestMilliseconds(clock.now) + markerOffset)
        }
        clock.advance(by: 1)
        sender.release(held)
        await pass.value
        return await clock.waitForSleeps(series.count + 1).last
    }

    @Test("a success written while a 500 is in flight clears the series: 10 s, not 160")
    func failureAfterInFlightSuccess() async throws {
        #expect(try await nextPause(series: [500, 500, 500, 500], held: 500, markerOffset: 0) == 10)
    }

    @Test("a success written while a 429 is in flight clears the series: 200 s, not 400")
    func throttleAfterInFlightSuccess() async throws {
        #expect(try await nextPause(series: [429], held: 429, markerOffset: 0) == 200)
    }

    @Test("a marker older than the last answer changes nothing")
    func olderMarkerIsIgnored() async throws {
        #expect(try await nextPause(series: [500, 500], held: 500, markerOffset: -100_000) == 40)
    }

    @Test("without a marker the series goes on")
    func noMarker() async throws {
        #expect(try await nextPause(series: [500, 500, 500, 500], held: 500, markerOffset: nil) == 160)
    }
}

//
//  BackgroundDeliveryGateTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Background delivery gate")
struct BackgroundDeliveryGateTests {

    private final class Finishes: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Bool] = []

        var values: [Bool] {
            lock.withLock { storage }
        }

        func append(_ value: Bool) {
            lock.withLock { storage.append(value) }
        }
    }

    enum Signal: Sendable {
        case events(Bool)
        case confirmations
        case now(Bool)
    }

    @Test("The system hears once that the background work is over: when both queues are done, with the result of the events, or at once when the time is up", arguments: [
        ([.events(true)], []),
        ([.confirmations], []),
        ([.events(true), .confirmations], [true]),
        ([.events(false), .confirmations], [false]),
        ([.confirmations, .events(true)], [true]),
        ([.confirmations, .events(false)], [false]),
        ([.events(true), .events(false), .confirmations, .events(false), .confirmations], [true]),
        ([.now(false)], [false]),
        ([.events(true), .now(false)], [false]),
        ([.events(true), .now(false), .confirmations, .now(true), .events(true)], [false]),
        ([.now(false), .events(true), .confirmations], [false])
    ] as [([Signal], [Bool])])
    func systemHearsOnce(signals: [Signal], expected: [Bool]) {
        let finishes = Finishes()
        let gate = BackgroundDeliveryGate { finishes.append($0) }

        for signal in signals {
            switch signal {
            case let .events(success): gate.eventsFinished(success: success)
            case .confirmations: gate.confirmationsFinished()
            case let .now(success): gate.finishNow(success: success)
            }
        }

        #expect(finishes.values == expected)
    }

    @Test("K22: signals from many threads at once finish the task exactly once")
    func concurrentSignalsFinishOnce() async {
        for _ in 0..<200 {
            let finishes = Finishes()
            let gate = BackgroundDeliveryGate { finishes.append($0) }

            await withTaskGroup(of: Void.self) { group in
                group.addTask { gate.eventsFinished(success: true) }
                group.addTask { gate.confirmationsFinished() }
                group.addTask { gate.eventsFinished(success: true) }
                group.addTask { gate.confirmationsFinished() }
            }

            #expect(finishes.values == [true])
        }
    }

    @Test("K22: finishNow racing both signals finishes the task exactly once")
    func concurrentFinishNowFinishesOnce() async {
        for _ in 0..<200 {
            let finishes = Finishes()
            let gate = BackgroundDeliveryGate { finishes.append($0) }

            await withTaskGroup(of: Void.self) { group in
                group.addTask { gate.eventsFinished(success: true) }
                group.addTask { gate.confirmationsFinished() }
                group.addTask { gate.finishNow(success: false) }
            }

            #expect(finishes.values.count == 1)
        }
    }
}

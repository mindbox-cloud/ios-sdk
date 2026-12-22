//
//  PushDeliveryConfirmationRegistryTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: one push, one series", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmationRegistryTests {

    private final class StartCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func start() -> Task<Void, Never> {
            lock.lock()
            value += 1
            lock.unlock()
            return Task {}
        }
    }

    @Test("The same key twice starts once and returns the same task")
    func sameKeyStartsOnce() {
        let registry = PushDeliveryConfirmationRegistry()
        let counter = StartCounter()

        let first = registry.task(for: "push", start: counter.start)
        let second = registry.task(for: "push", start: counter.start)

        #expect(counter.count == 1)
        #expect(first == second)
    }

    @Test("Two different keys start two tasks")
    func differentKeysStartTwice() {
        let registry = PushDeliveryConfirmationRegistry()
        let counter = StartCounter()

        let first = registry.task(for: "one", start: counter.start)
        let second = registry.task(for: "two", start: counter.start)

        #expect(counter.count == 2)
        #expect(first != second)
    }

    @Test("The key of a finished task stays known and its task can still be awaited")
    func finishedTaskStaysKnown() async {
        let registry = PushDeliveryConfirmationRegistry()
        let counter = StartCounter()

        let first = registry.task(for: "push", start: counter.start)
        await first.value
        let second = registry.task(for: "push", start: counter.start)
        await second.value

        #expect(counter.count == 1)
    }

    @Test("The oldest key is forgotten when the capacity is exceeded")
    func oldestKeyIsForgotten() {
        let registry = PushDeliveryConfirmationRegistry(capacity: 2)
        let counter = StartCounter()

        _ = registry.task(for: "a", start: counter.start)
        _ = registry.task(for: "b", start: counter.start)
        _ = registry.task(for: "c", start: counter.start)
        _ = registry.task(for: "c", start: counter.start)
        #expect(counter.count == 3)

        _ = registry.task(for: "a", start: counter.start)
        #expect(counter.count == 4)
    }

    @Test("Concurrent calls with one key start one task and all get it")
    func concurrentCallsShareOneTask() {
        let registry = PushDeliveryConfirmationRegistry()
        let counter = StartCounter()
        let resultsLock = NSLock()
        nonisolated(unsafe) var results: [Task<Void, Never>] = []

        DispatchQueue.concurrentPerform(iterations: 50) { _ in
            let task = registry.task(for: "push", start: counter.start)
            resultsLock.lock()
            results.append(task)
            resultsLock.unlock()
        }

        #expect(counter.count == 1)
        #expect(results.count == 50)
        #expect(Set(results).count == 1)
    }

    @Test("The default capacity is 100")
    func defaultCapacity() {
        #expect(PushDeliveryConfirmationRegistry.defaultCapacity == 100)
    }
}

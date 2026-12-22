//
//  MBLoggerCoreDataManagerTests.swift
//  MindboxLoggerTests
//
//  Created by Akylbek Utekeshev on 15.02.2023.
//  Copyright © 2023 Mikhail Barilov. All rights reserved.
//

import Testing
import Foundation
import CoreData
import UIKit
@preconcurrency @testable import MindboxLogger

@Suite("MBLoggerCoreDataManager", .tags(.storage, .storageState), .serialized)
struct MBLoggerCoreDataManagerTests {

    let manager: MBLoggerCoreDataManager
    let backgroundTasks: FakeBackgroundTaskScheduler
    let batchSizeConstant: Int

    init() {
        backgroundTasks = FakeBackgroundTaskScheduler()
        manager = MBLoggerCoreDataManager.makeIsolated(backgroundTasks: backgroundTasks)
        MBLoggerCoreDataManager.waitUntilReady(manager)
        try? manager.deleteAll()
        MBLoggerCoreDataManager.drainQueue(manager)
        batchSizeConstant = manager.debugBatchSize
    }

    // MARK: - CRUD

    @Test("A full batch is flushed and queryable by period")
    func createWithBatch() async throws {
        let message = "Test message"
        let timestamp = Date()

        await create(manager, message: message, timestamp: timestamp)
        let base = Date()
        for index in 1..<batchSizeConstant {
            await create(manager, message: "Log: \(index)",
                         timestamp: base.addingTimeInterval(Double(index) * 10))
        }

        let result = try manager.fetchPeriod(timestamp, timestamp)
        #expect(result.count == 1)
        #expect(result.first?.message == message)
        #expect(result.first?.timestamp == timestamp)
    }

    @Test("getFirstLog returns the oldest record")
    func fetchFirstLog() async throws {
        let t1 = Date().addingTimeInterval(-60)
        let t2 = Date().addingTimeInterval(-30)
        let t3 = Date()

        await create(manager, message: "Test message 1", timestamp: t1)
        await create(manager, message: "Test message 2", timestamp: t2)
        await create(manager, message: "Test message 3", timestamp: t3)
        await createRemaining(basedOn: 3)

        let first = try manager.getFirstLog()
        #expect(first?.message == "Test message 1")
        #expect(first?.timestamp == t1)
    }

    @Test("getLastLog returns the newest record")
    func fetchLastLog() async throws {
        let t1 = Date().addingTimeInterval(-60)
        let t2 = Date().addingTimeInterval(-30)
        let t3 = Date()

        await create(manager, message: "Test message 1", timestamp: t1)
        await create(manager, message: "Test message 2", timestamp: t2)
        await createRemaining(basedOn: 3, strategy: .reverseDefault)
        await create(manager, message: "Test message 3", timestamp: t3)

        let last = try manager.getLastLog()
        #expect(last?.message == "Test message 3")
        #expect(last?.timestamp == t3)
    }

    @Test("fetchPeriod returns the records inside the window, sorted ascending")
    func fetchPeriod() async throws {
        let t1 = Date().addingTimeInterval(-60)
        let t2 = Date().addingTimeInterval(-30)
        let t3 = Date()

        await createRemaining(strategy: .reverse(interval: 100))
        await create(manager, message: "Test message 1", timestamp: t1)
        await create(manager, message: "Test message 2", timestamp: t2)
        await create(manager, message: "Test message 3", timestamp: t3)
        await createRemaining(basedOn: 3, strategy: .sequentialDefault)

        let result = try manager.fetchPeriod(t1, t2)
        #expect(result.count == 2)
        #expect(result[0].message == "Test message 1")
        #expect(result[0].timestamp == t1)
        #expect(result[1].message == "Test message 2")
        #expect(result[1].timestamp == t2)
    }

    // MARK: - Background / foreground state

    @Test("Entering background flushes the buffer under a background task and ends it")
    func backgroundTransitionFlushesUnderTask() async throws {
        let inserts = recordActiveTasksOnInsert(manager, backgroundTasks)
        await createMessages(range: 1...3, strategy: .sequentialDefault)
        await postEnterBackground()
        await drain(manager)

        #expect(try manager.getLastLog()?.message == "Log: 3")
        #expect(inserts.wrappedValue == [1])
        #expect(backgroundTasks.began.count == 1)
        #expect(backgroundTasks.isBalanced)
    }

    @Test("Logs after the transition are written in batches, each under its own task; immediate mode is ignored")
    func lateBackgroundLogsAreWrittenUnderOwnTask() async throws {
        let inserts = recordActiveTasksOnInsert(manager, backgroundTasks)
        await create(manager, message: "before", timestamp: Date())
        await postEnterBackground()
        await drain(manager)

        manager.setImmediateWrite(true)
        await createMessages(range: 1...(batchSizeConstant + 1), strategy: .sequentialDefault)

        #expect(try manager.getLastLog()?.message == "Log: \(batchSizeConstant)")
        #expect(await onQueue(manager) { self.manager.debugLogBufferCount } == 1)
        #expect(inserts.wrappedValue.count == 2)
        #expect(inserts.wrappedValue.allSatisfy { $0 > 0 })
        #expect(backgroundTasks.began.count == 2)
        #expect(backgroundTasks.isBalanced)
    }

    @Test("A denied task keeps messages in memory, retries once per batch and replays them on foreground")
    func deniedBackgroundTaskDefersWrites() async throws {
        backgroundTasks.grantsTasks.wrappedValue = false
        await postEnterBackground()
        await createMessages(range: 1...(batchSizeConstant * 2), strategy: .sequentialDefault)

        #expect(try manager.getLastLog() == nil)
        #expect(await onQueue(manager) { self.manager.debugLogBufferCount } == batchSizeConstant * 2)
        #expect(backgroundTasks.requests == 3)

        await postEnterForeground()
        await drain(manager)
        let logs = try manager.fetchPeriod(.distantPast, .distantFuture)
        #expect(logs.count == batchSizeConstant * 2)
        #expect(logs.last?.message == "Log: \(batchSizeConstant * 2)")
    }

    @Test("The background buffer keeps only the newest messages up to its limit")
    func backgroundBufferDropsOldestMessages() async throws {
        let tasks = FakeBackgroundTaskScheduler(grantsTasks: false)
        let limit = 20
        let total = 25
        let m = MBLoggerCoreDataManager.makeIsolated(config: .tests(backgroundBufferLimit: limit), backgroundTasks: tasks)

        await postEnterBackground()
        let base = Date()
        for index in 1...total {
            await create(m, message: "Log: \(index)", timestamp: base.addingTimeInterval(Double(index)))
        }
        #expect(await onQueue(m) { m.debugLogBufferCount } == limit)

        await postEnterForeground()
        await drain(m)
        let logs = try m.fetchPeriod(.distantPast, .distantFuture)
        #expect(logs.map(\.message) == (total - limit + 1...total).map { "Log: \($0)" })
    }

    @Test("Expiration before the queued flush releases the task at once and skips the write")
    func expirationBeforeFlushReleasesImmediately() async throws {
        await create(manager, message: "pending", timestamp: Date())
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        manager.debugSerialQueue.async { _ = gate.wait(timeout: .now() + 5) }

        await postEnterBackground()
        #expect(backgroundTasks.activeCount == 1)
        await MainActor.run { backgroundTasks.expireActiveTasks() }
        #expect(backgroundTasks.activeCount == 0)

        gate.signal()
        await drain(manager)
        #expect(try manager.getLastLog() == nil)
        #expect(await onQueue(manager) { self.manager.debugLogBufferCount } == 1)
        #expect(backgroundTasks.ended.count == 1)
        #expect(backgroundTasks.isBalanced)
    }

    @Test("Expiration inside beginBackgroundTask ends the task once and skips the write")
    func expirationDuringBeginIsHandled() async throws {
        backgroundTasks.expiresImmediately.wrappedValue = true
        await create(manager, message: "pending", timestamp: Date())
        await postEnterBackground()
        await drain(manager)

        #expect(try manager.getLastLog() == nil)
        #expect(backgroundTasks.began.count == 1)
        #expect(backgroundTasks.isBalanced)
    }

    @Test("Expiration during a store request releases the task only after the request returns")
    func expirationWaitsForInFlightStoreRequest() async throws {
        let context = installHookedContext(manager)
        await create(manager, message: "in flight", timestamp: Date())
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        context.nextInsert.wrappedValue = {
            started.signal()
            _ = release.wait(timeout: .now() + 5)
        }

        await postEnterBackground()
        await wait(for: started)
        await MainActor.run { backgroundTasks.expireActiveTasks() }
        #expect(backgroundTasks.activeCount == 1)

        release.signal()
        await drain(manager)
        #expect(backgroundTasks.activeCount == 0)
        #expect(backgroundTasks.isBalanced)
        #expect(try manager.getLastLog()?.message == "in flight")
    }

    @Test("Expiration during an insert started in foreground keeps the transition task alive")
    func expirationDuringForegroundInsert() async throws {
        let context = installHookedContext(manager)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        context.nextInsert.wrappedValue = {
            started.signal()
            _ = release.wait(timeout: .now() + 5)
        }

        manager.setImmediateWrite(true)
        manager.create(message: "already writing", timestamp: Date())
        await wait(for: started)
        await postEnterBackground()
        await MainActor.run { backgroundTasks.expireActiveTasks() }
        #expect(backgroundTasks.activeCount == 1)

        release.signal()
        await drain(manager)
        #expect(backgroundTasks.began.count == 1)
        #expect(backgroundTasks.isBalanced)
        #expect(try manager.getLastLog()?.message == "already writing")
    }

    @Test("An immediate write queued in foreground is buffered if admission happens in background")
    func immediateWriteDeferredAtTransition() async throws {
        manager.setImmediateWrite(true)
        await drain(manager)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let admitting = DispatchSemaphore(value: 0)
        await onQueue {
            self.manager.debugBeforeForegroundWrite = {
                admitting.signal()
                _ = release.wait(timeout: .now() + 5)
            }
        }
        manager.create(message: "at transition", timestamp: Date())
        await wait(for: admitting)
        backgroundTasks.grantsTasks.wrappedValue = false
        await postEnterBackground()
        release.signal()
        await drain(manager)
        #expect(try manager.getLastLog() == nil)
        #expect(await onQueue { self.manager.debugLogBufferCount } == 1)
        await onQueue { self.manager.debugBeforeForegroundWrite = nil }

        await postEnterForeground()
        await drain(manager)
        #expect(try manager.fetchPeriod(.distantPast, .distantFuture).map(\.message) == ["at transition"])
    }

    @Test("Overlapping transitions end each of their own tasks exactly once")
    func overlappingBackgroundTransitions() async {
        await MainActor.run {
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        }
        await drain(manager)

        #expect(backgroundTasks.began.count == 2)
        #expect(backgroundTasks.isBalanced)
    }

    @Test("A background launch is detected without a transition notification")
    func backgroundLaunchWritesOnlyUnderTask() async throws {
        let tasks = FakeBackgroundTaskScheduler(launchesInBackground: true)
        let m = MBLoggerCoreDataManager.makeIsolated(backgroundTasks: tasks)
        await MainActor.run {}
        #expect(m.debugIsInBackground)

        let inserts = recordActiveTasksOnInsert(m, tasks)
        let base = Date()
        for index in 1...batchSizeConstant {
            await create(m, message: "Log: \(index)", timestamp: base.addingTimeInterval(Double(index)))
        }

        #expect(try m.getLastLog()?.message == "Log: \(batchSizeConstant)")
        #expect(inserts.wrappedValue == [1])
        #expect(tasks.isBalanced)
    }

    @Test("Until the launch state is read, a full batch is written only under a task; then foreground mode resumes")
    func batchBeforeLaunchStateIsProtected() async throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        DispatchQueue.main.async { _ = gate.wait(timeout: .now() + 5) }

        let tasks = FakeBackgroundTaskScheduler()
        let m = MBLoggerCoreDataManager.makeIsolated(backgroundTasks: tasks, waitsForLaunchState: false)
        let inserts = recordActiveTasksOnInsert(m, tasks)
        let base = Date()
        for index in 1...batchSizeConstant {
            await create(m, message: "Log: \(index)", timestamp: base.addingTimeInterval(Double(index)))
        }
        #expect(m.debugIsInBackground)
        #expect(inserts.wrappedValue == [1])

        gate.signal()
        await MainActor.run {}
        await drain(m)
        #expect(!m.debugIsInBackground)
        #expect(tasks.isBalanced)
    }

    @Test("Transition notifications posted off the main thread are applied on main")
    func offMainNotificationsHopToMain() async {
        await postOffMain(UIApplication.didEnterBackgroundNotification)
        await MainActor.run {}
        #expect(manager.debugIsInBackground)

        await postOffMain(UIApplication.willEnterForegroundNotification)
        await MainActor.run {}
        #expect(!manager.debugIsInBackground)

        await drain(manager)
        #expect(backgroundTasks.began.count == 1)
        #expect(backgroundTasks.isBalanced)
    }

    @Test("A trim requested in background is deferred to the next foreground entry", .tags(.trimming))
    func trimIsDeferredInBackground() async throws {
        manager.debugResetCooldown()
        manager.setImmediateWrite(true)
        let total = 20
        await createMessages(range: 0..<total, strategy: .sequentialDefault)

        await postEnterBackground()
        await drain(manager)
        manager.debugSerialQueue.async { self.manager.debugTrimIfNeeded(precomputedSizeKB: Int.max) }
        await drain(manager)
        #expect(try manager.fetchPeriod(.distantPast, .distantFuture).count == total)
        #expect(await onQueue(manager) { self.manager.debugIsTrimDeferred })

        await postEnterForeground()
        await drain(manager)
        #expect(await onQueue(manager) { self.manager.debugIsTrimDeferred } == false)
    }

    @Test("Background and foreground transitions keep an explicitly requested immediate-write mode")
    func transitionsKeepImmediateWriteMode() async {
        manager.setImmediateWrite(true)
        await postEnterBackground()
        await postEnterForeground()
        await drain(manager)
        #expect(await onQueue(manager) { self.manager.debugWritesImmediately })
    }

    @Test("Protected flush persists the buffer without enabling immediate writes")
    func flushBufferInBackground() async throws {
        let half = batchSizeConstant / 2
        await createMessages(range: 1...half, strategy: .sequentialDefault)
        await postEnterBackground()
        await drain(manager)
        #expect(try manager.getLastLog()?.message == "Log: \(half)")
        #expect(await onQueue(manager) { self.manager.debugWritesImmediately } == false)
    }

    @Test("Single-log mode persists each message immediately")
    func singleLogModeWritesEachMessageImmediately() async throws {
        manager.setImmediateWrite(true)
        await drain(manager)

        let count = Int.random(in: 1..<batchSizeConstant)
        let base = Date()
        for index in 1...count {
            let timestamp = base.addingTimeInterval(Double(index))
            await create(manager, message: "Log: \(index)", timestamp: timestamp)
            let last = try manager.getLastLog()
            #expect(last?.timestamp == timestamp)
            #expect(last?.message == "Log: \(index)")
        }

        #expect(try manager.getLastLog()?.message == "Log: \(count)")
        #expect(try manager.fetchPeriod(.distantPast, .distantFuture).count == count)
    }

    // MARK: - Trimming

    @Test("Trim caps at the max fraction when way over the limit", .tags(.trimming))
    func trimCapsAtMaxFractionWhenWayOverLimit() async throws {
        #expect(manager.debugIsStoreLoaded)
        manager.debugResetCooldown()
        manager.setImmediateWrite(true)
        await drain(manager)

        let total = 100
        await createMessages(range: 0..<total, strategy: .sequentialDefault)

        manager.debugSerialQueue.async { self.manager.debugTrimIfNeeded(precomputedSizeKB: Int.max) }
        await drain(manager)

        let left = try manager.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == total / 2)
        #expect(left.first?.message == "Log: \(total / 2)")
        #expect(left.last?.message == "Log: \(total - 1)")
    }

    @Test("Trim is a no-op at or below the limit", .tags(.trimming))
    func trimNoOperationWhenBelowOrEqualLimit() async throws {
        #expect(manager.debugIsStoreLoaded)
        manager.debugResetCooldown()
        manager.setImmediateWrite(true)
        await drain(manager)

        let total = 20
        await createMessages(range: 0..<total, strategy: .sequentialDefault)

        manager.debugSerialQueue.async { self.manager.debugTrimIfNeeded(precomputedSizeKB: 50) }
        await drain(manager)
        #expect(try manager.fetchPeriod(.distantPast, .distantFuture).count == total)

        manager.debugSerialQueue.async { self.manager.debugTrimIfNeeded(precomputedSizeKB: 128) }
        await drain(manager)
        #expect(try manager.fetchPeriod(.distantPast, .distantFuture).count == total)
    }

    @Test("Trim respects the min fraction when slightly over the limit", .tags(.trimming))
    func trimRespectsMinFractionWhenSlightlyOverLimit() async throws {
        #expect(manager.debugIsStoreLoaded)
        manager.debugResetCooldown()
        manager.setImmediateWrite(true)
        await drain(manager)

        let total = 100
        await createMessages(range: 0..<total, strategy: .sequentialDefault)

        let fraction = try #require(manager.debugComputeTrimFraction(sizeKB: 129, limitKB: 128))
        try manager.deleteOldestLogs(fraction: fraction)

        let left = try manager.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == 84)
        #expect(left.first?.message == "Log: 16")
    }

    @Test("Trim rounds the delete count to the nearest whole record", .tags(.trimming))
    func trimRoundingBehavior() async throws {
        #expect(manager.debugIsStoreLoaded)
        manager.debugResetCooldown()
        manager.setImmediateWrite(true)
        await drain(manager)

        await createMessages(range: 0..<3, strategy: .sequentialDefault)

        try manager.deleteOldestLogs(fraction: 1.0 / 3.0)
        var left = try manager.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == 2)
        #expect(left.first?.message == "Log: 1")

        try manager.deleteOldestLogs(fraction: 2.0 / 3.0)
        left = try manager.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == 1)
        #expect(left.first?.message == "Log: 2")
    }

    @Test("Trim respects the cooldown between runs", .tags(.trimming))
    func trimRespectsCooldown() async throws {
        let m = MBLoggerCoreDataManager.makeIsolated(config: .default)
        #expect(m.debugIsStoreLoaded)
        m.debugResetCooldown()
        m.setImmediateWrite(true)
        await drain(m)

        let total = 40
        let base = Date()
        for index in 0..<total {
            await create(m, message: "Log: \(index)", timestamp: base.addingTimeInterval(Double(index)))
        }

        m.debugSerialQueue.async { m.debugTrimIfNeeded(precomputedSizeKB: Int.max) }
        await drain(m)
        var left = try m.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == 20)
        #expect(left.first?.message == "Log: 20")

        m.debugSerialQueue.async { m.debugTrimIfNeeded(precomputedSizeKB: Int.max) }
        await drain(m)
        left = try m.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == 20)

        m.debugResetCooldown()
        m.debugSerialQueue.async { m.debugTrimIfNeeded(precomputedSizeKB: Int.max) }
        await drain(m)
        left = try m.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == 10)
        #expect(left.first?.message == "Log: 30")
    }

    @Test("Trim deletes the oldest records first", .tags(.trimming))
    func trimDeletesOldestFirst() async throws {
        #expect(manager.debugIsStoreLoaded)
        manager.debugResetCooldown()
        manager.setImmediateWrite(true)
        await drain(manager)

        let base = Date()
        for index in 0..<5 {
            await create(manager, message: "OLD\(index)", timestamp: base.addingTimeInterval(Double(index)))
        }
        for index in 0..<5 {
            await create(manager, message: "NEW\(index)", timestamp: base.addingTimeInterval(Double(100 + index)))
        }

        try manager.deleteOldestLogs(fraction: 0.5)
        let left = try manager.fetchPeriod(.distantPast, .distantFuture)
        #expect(left.count == 5)
        #expect(left.allSatisfy { $0.message.hasPrefix("NEW") })
    }

    @Test("The write counter resets after the configured number of writes", .tags(.trimming))
    func writeCounter() async {
        let perTrim = manager.debugLimitTheNumberOfOperationsBeforeCheckingIfDeletionIsRequired
        let logsToCreate = batchSizeConstant * perTrim - 1

        await createMessages(range: 1...logsToCreate, strategy: .sequentialDefault)
        #expect(await onQueue { self.manager.debugWriteCount } == perTrim - 1)

        await create(manager, message: "Log: 0", timestamp: Date())
        #expect(await onQueue { self.manager.debugWriteCount } == 0)
    }

    // MARK: - Bootstrap

    @Test("Bootstrap enables storage and sets the context flags")
    func bootstrapEnabledSetsContextFlags() {
        let m = MBLoggerCoreDataManager.makeIsolated()
        MBLoggerCoreDataManager.waitUntilReady(m)

        #expect(m.storageState == .enabled)
        #expect(m.debugHasPersistentStore)
        #expect(m.debugContext != nil)
        #expect(m.debugIsStoreLoaded)
        #expect(m.debugLogBufferCapacity >= m.debugBatchSize)
    }

    @Test("Bootstrap disables storage when the loader fails")
    func bootstrapDisabledWhenLoaderFails() {
        let failing = MBLoggerCoreDataManager(debug: true, config: .default, loader: AlwaysFailLoader())
        MBLoggerCoreDataManager.waitUntilReady(failing)

        #expect(failing.storageState == .disabled)
        #expect(failing.debugHasPersistentStore == false)
        #expect(failing.debugContext == nil)
        #expect(failing.debugIsStoreLoaded == false)
    }
}

// MARK: - Async helpers

private extension MBLoggerCoreDataManagerTests {

    enum TimeStrategy {
        case none
        case sequential(interval: TimeInterval)
        case reverse(interval: TimeInterval)

        static let sequentialDefault = TimeStrategy.sequential(interval: 1)
        static let reverseDefault = TimeStrategy.reverse(interval: 1)

        func timestamp(baseDate: Date, index: Int) -> Date {
            switch self {
            case .none: return baseDate
            case .sequential(let interval): return baseDate.addingTimeInterval(Double(index) * interval)
            case .reverse(let interval): return baseDate.addingTimeInterval(Double(index) * -interval)
            }
        }
    }

    func create(_ m: MBLoggerCoreDataManager, message: String, timestamp: Date) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            m.create(message: message, timestamp: timestamp) { continuation.resume() }
        }
    }

    func drain(_ m: MBLoggerCoreDataManager) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            m.debugSerialQueue.async { continuation.resume() }
        }
    }

    func onQueue<T>(_ body: @escaping () -> T) async -> T {
        await onQueue(manager, body)
    }

    func onQueue<T>(_ m: MBLoggerCoreDataManager, _ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            m.debugSerialQueue.async { continuation.resume(returning: body()) }
        }
    }

    func postEnterBackground() async {
        await MainActor.run {
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        }
    }

    func postEnterForeground() async {
        await MainActor.run {
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        }
    }

    func postOffMain(_ name: Notification.Name) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                NotificationCenter.default.post(name: name, object: nil)
                continuation.resume()
            }
        }
    }

    func wait(for semaphore: DispatchSemaphore) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                _ = semaphore.wait(timeout: .now() + 5)
                continuation.resume()
            }
        }
    }

    func installHookedContext(_ m: MBLoggerCoreDataManager) -> HookedInsertContext {
        let context = HookedInsertContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = m.debugContext?.persistentStoreCoordinator
        m.debugContext = context
        return context
    }

    func recordActiveTasksOnInsert(_ m: MBLoggerCoreDataManager, _ tasks: FakeBackgroundTaskScheduler) -> Locked<[Int]> {
        let inserts = Locked(wrappedValue: [Int]())
        installHookedContext(m).everyInsert.wrappedValue = {
            inserts.mutate { $0.append(tasks.activeCount) }
        }
        return inserts
    }

    func createMessages<R: RangeExpression>(range: R, strategy: TimeStrategy = .none) async where R.Bound == Int {
        let baseDate = Date()
        for index in range.relative(to: 0..<Int.max) {
            await create(manager, message: "Log: \(index)", timestamp: strategy.timestamp(baseDate: baseDate, index: index))
        }
    }

    func createRemaining(basedOn manual: Int = 0, strategy: TimeStrategy = .none) async {
        let baseDate = Date()
        for index in 1...(batchSizeConstant - manual) {
            await create(manager, message: "Log: \(index)", timestamp: strategy.timestamp(baseDate: baseDate, index: index))
        }
    }
}

private extension LoggerDBConfig {
    static func tests(backgroundBufferLimit: Int) -> LoggerDBConfig {
        let base = LoggerDBConfig.tests
        return LoggerDBConfig(
            dbSizeLimitKB: base.dbSizeLimitKB,
            lowWaterRatio: base.lowWaterRatio,
            minDeleteFraction: base.minDeleteFraction,
            maxDeleteFraction: base.maxDeleteFraction,
            batchSize: base.batchSize,
            writesPerTrimCheck: base.writesPerTrimCheck,
            trimCooldownSec: base.trimCooldownSec,
            backgroundBufferLimit: backgroundBufferLimit
        )
    }
}

private final class HookedInsertContext: NSManagedObjectContext, @unchecked Sendable {
    let everyInsert = Locked<(() -> Void)?>(wrappedValue: nil)
    let nextInsert = Locked<(() -> Void)?>(wrappedValue: nil)

    override func execute(_ request: NSPersistentStoreRequest) throws -> NSPersistentStoreResult {
        if request is NSBatchInsertRequest {
            everyInsert.wrappedValue?()
            nextInsert.exchange(nil)?()
        }
        return try super.execute(request)
    }
}

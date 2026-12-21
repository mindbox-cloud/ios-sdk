import Testing
import Foundation
import UIKit
@testable import MindboxLogger

@Suite("Background flush: one task per background transition", .tags(.concurrency))
@MainActor
struct BackgroundFlushTests {

    private static let recordTime: Int64 = 1_765_792_800_123

    @Test func oneTaskPerTransitionIsEndedByTheMarker() {
        let scheduler = FakeScheduler()
        let marker = ManualQueue()
        let flush = BackgroundFlush(scheduler: scheduler, enqueue: marker.enqueue)
        flush.didEnterBackground()
        #expect(scheduler.beginCount == 1)
        #expect(scheduler.ended == [])
        marker.runAll()
        #expect(scheduler.ended == [1])
    }

    @Test func expirationEndsTheTaskAndTheLateMarkerDoesNotEndItAgain() {
        let scheduler = FakeScheduler()
        let marker = ManualQueue()
        let flush = BackgroundFlush(scheduler: scheduler, enqueue: marker.enqueue)
        flush.didEnterBackground()
        scheduler.expire(task: 1)
        #expect(scheduler.ended == [1])
        marker.runAll()
        #expect(scheduler.ended == [1])
    }

    @Test func markerThenExpirationEndsOnce() {
        let scheduler = FakeScheduler()
        let marker = ManualQueue()
        let flush = BackgroundFlush(scheduler: scheduler, enqueue: marker.enqueue)
        flush.didEnterBackground()
        marker.runAll()
        scheduler.expire(task: 1)
        #expect(scheduler.ended == [1])
    }

    @Test func twoTransitionsEndTheirOwnTasks() {
        let scheduler = FakeScheduler()
        let marker = ManualQueue()
        let flush = BackgroundFlush(scheduler: scheduler, enqueue: marker.enqueue)
        flush.didEnterBackground()
        flush.didEnterBackground()
        #expect(scheduler.beginCount == 2)
        scheduler.expire(task: 2)
        #expect(scheduler.ended == [2])
        marker.runAll()
        #expect(scheduler.ended == [2, 1])
        scheduler.expire(task: 1)
        #expect(scheduler.ended == [2, 1])
    }

    @Test func invalidTaskIdentifierIsNotEndedAndTheMarkerIsStillEnqueued() {
        let scheduler = FakeScheduler(returnsInvalid: true)
        let marker = ManualQueue()
        let flush = BackgroundFlush(scheduler: scheduler, enqueue: marker.enqueue)
        flush.didEnterBackground()
        #expect(marker.pendingCount == 1)
        marker.runAll()
        #expect(scheduler.ended == [])
    }

    @Test func linesAppendedBeforeBackgroundAreOnDiskWhenTheTaskEnds() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackgroundFlushTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = LogFileDirectory(url: root.appendingPathComponent("v1", isDirectory: true))
        let launch = LaunchContext(id: "first", sdk: "2.18.0", bundle: "b", app: "1.0 (1)", os: "26.0.0", model: "m")
        let queue = DispatchQueue(label: "BackgroundFlushTests.store")
        let store = LogFileStore(
            directory: directory,
            quota: 10_485_760,
            launch: launch,
            queue: queue,
            console: RecordingLogConsole(),
            now: { Date(timeIntervalSince1970: 1_765_792_800) }
        )
        let records = (1...3).map { LogRecord(time: Self.recordTime, level: .info, category: "general", message: "r\($0)") }
        let scheduler = FakeScheduler()
        var linesWhenTheTaskEnded: [LogLine]?
        scheduler.onEnd = {
            linesWhenTheTaskEnded = try? LogFileReader(directory: directory).window(from: Self.recordTime, to: Self.recordTime).lines
        }
        let storeBusy = DispatchSemaphore(value: 0)
        queue.async { storeBusy.wait() }
        records.forEach { store.append($0) }
        BackgroundFlush(scheduler: scheduler, enqueue: store.perform).didEnterBackground()
        #expect(scheduler.ended == [])
        storeBusy.signal()
        try #require(scheduler.waitForEnd())
        #expect(linesWhenTheTaskEnded == [.launch(time: 1_765_792_800_000, launch)] + records.map(LogLine.record))
    }

    @Test func willTerminateReturnsAsSoonAsTheMarkerRunsAndBeginsNoTask() {
        let scheduler = FakeScheduler()
        let flush = BackgroundFlush(scheduler: scheduler, enqueue: runOnGlobalQueue)
        let elapsed = Self.nanosecondsTaken { flush.willTerminate(timeout: 10) }
        #expect(elapsed < 5_000_000_000)
        #expect(scheduler.beginCount == 0)
    }

    @Test func willTerminateReturnsAfterTheTimeoutWhenTheMarkerNeverRuns() {
        let flush = BackgroundFlush(scheduler: FakeScheduler(), enqueue: { _ in })
        let elapsed = Self.nanosecondsTaken { flush.willTerminate(timeout: 0.2) }
        #expect(elapsed >= 200_000_000)
        #expect(elapsed < 2_000_000_000)
    }

    private static func nanosecondsTaken(_ work: () -> Void) -> UInt64 {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return DispatchTime.now().uptimeNanoseconds - start
    }
}

private func runOnGlobalQueue(_ block: @escaping () -> Void) {
    DispatchQueue.global().async(execute: block)
}

private final class ManualQueue {
    private var blocks: [() -> Void] = []

    var pendingCount: Int { blocks.count }

    func enqueue(_ block: @escaping () -> Void) {
        blocks.append(block)
    }

    func runAll() {
        let ready = blocks
        blocks = []
        ready.forEach { $0() }
    }
}

private final class FakeScheduler: BackgroundTaskScheduling {
    var onEnd: (() -> Void)?

    @Locked private var expirations: [() -> Void] = []
    @Locked private(set) var ended: [Int] = []

    private let returnsInvalid: Bool
    private let endArrived = DispatchSemaphore(value: 0)

    init(returnsInvalid: Bool = false) {
        self.returnsInvalid = returnsInvalid
    }

    var beginCount: Int { expirations.count }

    func begin(name: String, expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        let count = $expirations.mutate { expirations -> Int in
            expirations.append(expiration)
            return expirations.count
        }
        return returnsInvalid ? .invalid : UIBackgroundTaskIdentifier(rawValue: count)
    }

    func end(_ id: UIBackgroundTaskIdentifier) {
        onEnd?()
        $ended.mutate { $0.append(id.rawValue) }
        endArrived.signal()
    }

    func expire(task: Int) {
        expirations[task - 1]()
    }

    func waitForEnd() -> Bool {
        endArrived.wait(timeout: .now() + 2) == .success
    }
}

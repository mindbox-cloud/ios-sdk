import Testing
import Foundation
@testable import MindboxLogger

@Suite("MBLogStore: the public log API over the log files", .tags(.storage))
struct MBLogStoreTests {

    private static let base = Date(timeIntervalSince1970: 1_765_792_800.25)

    private let isolated = IsolatedMBLogStore()

    private var store: MBLogStore {
        isolated.store
    }

    @Test func getFirstAndLastLogReturnEarliestAndLatest() throws {
        let earliest = Self.base
        let middle = Self.base.addingTimeInterval(30)
        let latest = Self.base.addingTimeInterval(60)
        append("Test message 2", at: middle)
        append("Test message 3", at: latest)
        append("Test message 1", at: earliest)
        let first = try store.getFirstLog()
        let last = try store.getLastLog()
        #expect(first?.message == "Test message 1")
        #expect(first?.timestamp == earliest)
        #expect(last?.message == "Test message 3")
        #expect(last?.timestamp == latest)
    }

    @Test func fetchPeriodDescendingReversesTheOrder() throws {
        let times = (0...4).map { Self.base.addingTimeInterval(Double($0) * 30) }
        for (index, time) in times.enumerated() {
            append("Test message \(index)", at: time)
        }
        let ascending = try store.fetchPeriod(times[1], times[3])
        let descending = try store.fetchPeriod(times[1], times[3], ascending: false)
        #expect(ascending.map(\.message) == ["Test message 1", "Test message 2", "Test message 3"])
        #expect(ascending.map(\.timestamp) == [times[1], times[2], times[3]])
        #expect(descending.map(\.message) == ["Test message 3", "Test message 2", "Test message 1"])
    }

    @Test func deleteAllEmptiesTheStoreAndCompletesWithoutBlocking() throws {
        let store = self.store
        append("Test message", at: Self.base)
        let storeBusy = DispatchSemaphore(value: 0)
        isolated.queue.async { storeBusy.wait() }
        let returned = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try? store.deleteAll()
            returned.signal()
        }
        let returnedWhileTheStoreWasBusy = returned.wait(timeout: .now() + 2) == .success
        storeBusy.signal()
        #expect(returnedWhileTheStoreWasBusy)
        #expect(try store.getFirstLog() == nil)
        #expect(try store.fetchPeriod(.distantPast, .distantFuture).isEmpty)
        #expect(isolated.directory.files().isEmpty)
    }

    @Test func startupRemovesTheLegacyCoreDataLogFiles() throws {
        let legacy = FileManager.default.temporaryDirectory
            .appendingPathComponent("MBLogStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: legacy) }
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        for name in ["CDLogMessage.sqlite", "CDLogMessage.sqlite-wal", "CDLogMessage.sqlite-shm"] {
            try Data("x".utf8).write(to: legacy.appendingPathComponent(name))
        }
        let started = IsolatedMBLogStore(legacyLocations: [legacy])
        started.queue.sync {}
        #expect(try FileManager.default.contentsOfDirectory(atPath: legacy.path) == [])
    }

    private func append(_ message: String, at date: Date) {
        store.append(level: .debug, category: .general, message: message, date: date, consoleSubsystem: nil)
    }
}

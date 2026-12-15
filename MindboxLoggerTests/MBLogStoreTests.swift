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

    private func append(_ message: String, at date: Date) {
        store.append(level: .debug, category: .general, message: message, date: date)
    }
}

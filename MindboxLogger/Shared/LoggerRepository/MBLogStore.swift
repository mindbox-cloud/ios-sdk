import Foundation
import os
import UIKit.UIApplication

@_spi(Internal)
public struct LogExport {

    public let firstLogTime: Date?

    public let lastLogTime: Date?

    public let lines: [String]

    public let isTruncated: Bool
}

public final class MBLogStore {

    public static let shared = MBLogStore(
        store: LogFileStore(
            directory: .caches(),
            quota: LoggerDBConfig.default.dbSizeLimitKB * 1024,
            launch: .current(),
            queue: DispatchQueue(label: "com.Mindbox.loggerManager", qos: .utility),
            console: OSLogConsole()
        ),
        legacyLocations: {
            LegacyLogStoreCleanup.locations(applicationGroupIdentifier: MBLoggerUtilitiesFetcher().applicationGroupIdentifier)
        }
    )

    private let store: LogFileStore
    private let observers: [NSObjectProtocol]

    init(store: LogFileStore, legacyLocations: @escaping () -> [URL]) {
        self.store = store
        store.perform {
            let signposter = OSSignposter.logStore
            let interval = signposter.beginInterval("log.startup")
            LegacyLogStoreCleanup(directories: legacyLocations()).run()
            signposter.endInterval("log.startup", interval)
        }
        let flush = BackgroundFlush(scheduler: UIApplicationBackgroundTasks(), enqueue: store.perform)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                flush.didEnterBackground()
            },
            center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
                flush.willTerminate()
            }
        ]
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    public func getFirstLog() throws -> LogMessage? {
        store.read { $0.first() }.map(Self.message)
    }

    public func getLastLog() throws -> LogMessage? {
        store.read { $0.last() }.map(Self.message)
    }

    public func fetchPeriod(_ from: Date, _ to: Date, ascending: Bool = true) throws -> [LogMessage] {
        let messages = readWindow(from: from, to: to).lines.compactMap(Self.message)
        return ascending ? messages : messages.reversed()
    }

    @_spi(Internal)
    public func export(from: Date, to: Date, byteLimit: Int) -> LogExport {
        let window = store.read {
            $0.window(from: LogRecord.time(of: from), to: LogRecord.time(of: to), byteLimit: byteLimit)
        }
        return LogExport(
            firstLogTime: window.firstLogTime.map(Self.date),
            lastLogTime: window.lastLogTime.map(Self.date),
            lines: window.lines.map(\.exportLine),
            isTruncated: window.isTruncated
        )
    }

    public func deleteAll() throws {
        store.deleteAll()
    }

    func append(level: LogLevel, category: LogCategory, message: String, date: Date, consoleSubsystem: String?) {
        store.append(Self.record(level: level, category: category, message: message, date: date), consoleSubsystem: consoleSubsystem)
    }

    func readWindow(from: Date, to: Date) -> LogWindow {
        store.read { $0.window(from: LogRecord.time(of: from), to: LogRecord.time(of: to)) }
    }

    private static func record(level: LogLevel, category: LogCategory, message: String, date: Date) -> LogRecord {
        LogRecord(time: LogRecord.time(of: date), level: level, category: category.rawValue, message: message)
    }

    private static func message(_ line: LogLine) -> LogMessage? {
        guard case let .record(record) = line else {
            return nil
        }
        return message(record)
    }

    private static func message(_ record: LogRecord) -> LogMessage {
        LogMessage(timestamp: date(record.time), message: record.message)
    }

    private static func date(_ time: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time) / 1000)
    }
}

@available(*, deprecated, renamed: "MBLogStore")
public typealias MBLoggerCoreDataManager = MBLogStore

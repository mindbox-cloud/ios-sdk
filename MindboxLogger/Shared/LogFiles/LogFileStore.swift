import Foundation
import os

protocol LogFileWriting {
    func write(contentsOf data: Data) throws
    func seekToEnd() throws -> UInt64
    func close() throws
}

extension FileHandle: LogFileWriting {}

extension OSSignposter {
    static let logStore = OSSignposter(logHandle: OSLog(subsystem: Logger.subsystem, category: .dynamicTracing))
}

final class LogStoreErrorConsole {
    @Locked var level: LogLevel = .error

    private let console: LogConsole
    private let now: () -> Date

    init(console: LogConsole, now: @escaping () -> Date) {
        self.console = console
        self.now = now
    }

    func write(_ message: String) {
        guard level <= .error else {
            return
        }
        console.write(.storeError("Log store error: \(message)", at: now()), subsystem: Logger.subsystem)
    }

    @discardableResult
    func attempt<Result>(_ step: String, _ work: () throws -> Result) -> Result? {
        do {
            return try work()
        } catch {
            write("\(step) \(error.codes)")
            return nil
        }
    }
}

final class LogFileStore {

    private struct PendingRecord {
        let record: LogRecord
        let consoleSubsystem: String?
    }

    private struct Taken {
        let records: [PendingRecord]
        let deletedCount: Int?
        let overflowCount: Int
    }

    private struct Pending {
        var records: [PendingRecord] = []
        var size = 0
        var overflowCount = 0
        var drainScheduled = false
        var deletedCount: Int?

        mutating func add(_ record: PendingRecord, size recordSize: Int, limit: Int) {
            guard size + recordSize <= limit else {
                overflowCount += 1
                return
            }
            records.append(record)
            size += recordSize
        }

        mutating func claimDrain() -> Bool {
            let claimed = !drainScheduled
            drainScheduled = true
            return claimed
        }

        mutating func take() -> Taken {
            let taken = Taken(
                records: records,
                deletedCount: deletedCount,
                overflowCount: overflowCount
            )
            self = Pending()
            return taken
        }
    }

    private struct StoredFile {
        let file: LogFile
        let size: Int
    }

    private struct OpenFile {
        let file: LogFile
        let writer: LogFileWriting
        var size: Int
    }

    private struct Chunk {
        var data = Data()
        var launchLineEnd: Int?
        var reportEnd: Int?
        var recordsStart = 0
    }

    private static let openRetryDelay: TimeInterval = 1
    private static let pendingRecordOverhead = 128
    private static let backlogReason = "backlog"

    let errorConsole: LogStoreErrorConsole

    private let directory: LogFileDirectory
    private let fileLimit: Int
    private let quota: Int
    private let launch: LaunchContext
    private let launchTime: Int64
    private let queue: DispatchQueue
    private let console: LogConsole
    private let now: () -> Date
    private let openWriter: (URL) throws -> LogFileWriting
    private let pendingLimit: Int
    private let messageLimit: Int
    private let signposter = OSSignposter.logStore

    @Locked private var pending = Pending()

    private var older: [StoredFile] = []
    private var current: OpenFile?
    private var launchLineOwed = true
    private var separatorOwed = false
    private var droppedCount = 0
    private var dropReasons: [String] = []
    private var nextOpenAttempt = Date.distantPast

    init(
        directory: LogFileDirectory,
        fileLimit: Int = 1_048_576,
        quota: Int,
        pendingLimit: Int = 8_388_608,
        messageLimit: Int = 524_288,
        launch: LaunchContext,
        queue: DispatchQueue,
        console: LogConsole,
        now: @escaping () -> Date = Date.init,
        openWriter: @escaping (URL) throws -> LogFileWriting = { try FileHandle(forWritingTo: $0) }
    ) {
        self.directory = directory
        self.fileLimit = fileLimit
        self.quota = quota
        self.launch = launch
        launchTime = LogRecord.time(of: now())
        self.queue = queue
        self.console = console
        errorConsole = LogStoreErrorConsole(console: console, now: now)
        self.now = now
        self.openWriter = openWriter
        self.pendingLimit = pendingLimit
        self.messageLimit = messageLimit
    }

    func append(_ record: LogRecord, consoleSubsystem: String? = nil) {
        let messageSize = record.message.utf8.count
        let entry = PendingRecord(
            record: messageSize > messageLimit ? truncated(record, size: messageSize) : record,
            consoleSubsystem: consoleSubsystem
        )
        let size = min(messageSize, messageLimit) + Self.pendingRecordOverhead
        scheduleDrain { $0.add(entry, size: size, limit: pendingLimit) }
    }

    func perform(_ work: @escaping () -> Void) {
        queue.async {
            self.drain()
            work()
        }
    }

    func deleteAll() {
        scheduleDrain { $0.deletedCount = $0.records.count }
    }

    func read<T>(_ body: (LogFileReader) throws -> T) rethrows -> T {
        try queue.sync {
            drain()
            let interval = signposter.beginInterval("log.read")
            defer { signposter.endInterval("log.read", interval) }
            return try body(LogFileReader(directory: directory, dropReport: dropReport()))
        }
    }

    private func truncated(_ record: LogRecord, size: Int) -> LogRecord {
        let utf8 = record.message.utf8
        var end = utf8.index(utf8.startIndex, offsetBy: messageLimit)
        while UTF8.isContinuation(utf8[end]) {
            end = utf8.index(before: end)
        }
        let head = String(bytes: utf8[..<end], encoding: .utf8) ?? ""
        return LogRecord(
            time: record.time,
            level: record.level,
            category: record.category,
            message: "\(head)… [truncated, \(size) bytes in total]"
        )
    }

    private func scheduleDrain(after change: (inout Pending) -> Void) {
        let schedulesDrain = $pending.mutate { state -> Bool in
            change(&state)
            return state.claimDrain()
        }
        if schedulesDrain {
            queue.async { self.drain() }
        }
    }

    private func drain() {
        let taken = $pending.mutate { $0.take() }
        if taken.deletedCount != nil {
            removeAllFiles()
        }
        if taken.overflowCount > 0 {
            droppedCount += taken.overflowCount
            addDropReason(Self.backlogReason)
            errorConsole.write(Self.dropMessage(taken.overflowCount, reasons: [Self.backlogReason]))
        }
        let kept = taken.records.dropFirst(taken.deletedCount ?? 0)
        if !kept.isEmpty {
            write(kept)
        }
        for entry in taken.records {
            if let subsystem = entry.consoleSubsystem {
                console.write(entry.record, subsystem: subsystem)
            }
        }
    }

    private func write(_ records: ArraySlice<PendingRecord>) {
        let interval = signposter.beginInterval("log.write")
        var lineCount = 0
        var byteCount = 0
        var next = records.startIndex
        while next < records.endIndex {
            var slice: [Data] = []
            var sliceSize = 0
            repeat {
                let line = LogLine.record(records[next].record).encoded()
                slice.append(line)
                sliceSize += line.count
                next += 1
            } while next < records.endIndex && !isFull(sliceSize)
            write(slice)
            lineCount += slice.count
            byteCount += sliceSize
        }
        signposter.endInterval("log.write", interval, "\(lineCount) lines, \(byteCount) bytes")
    }

    private func write(_ lines: [Data]) {
        var next = lines.startIndex
        while next < lines.endIndex {
            guard let file = openFileIfNeeded() else {
                droppedCount += lines.endIndex - next
                return
            }
            var chunk = startChunk()
            let first = next
            repeat {
                chunk.data.append(lines[next])
                next += 1
            } while next < lines.endIndex && !isFull(file.size + chunk.data.count)
            commit(chunk, records: lines[first..<next], to: file)
        }
    }

    private func startChunk() -> Chunk {
        var chunk = Chunk()
        if separatorOwed {
            chunk.data.append(Byte.lineFeed)
        }
        if launchLineOwed {
            chunk.data.append(LogLine.launch(time: launchTime, launch).encoded())
            chunk.launchLineEnd = chunk.data.count
        }
        if let report = dropReport() {
            chunk.data.append(LogLine.record(report).encoded())
            chunk.reportEnd = chunk.data.count
        }
        chunk.recordsStart = chunk.data.count
        return chunk
    }

    private func dropReport() -> LogRecord? {
        guard droppedCount > 0 else {
            return nil
        }
        return .storeError(Self.dropMessage(droppedCount, reasons: dropReasons), at: now())
    }

    private static func dropMessage(_ count: Int, reasons: [String]) -> String {
        "dropped \(count) lines: \(reasons.joined(separator: ", "))"
    }

    private func commit(_ chunk: Chunk, records: ArraySlice<Data>, to file: OpenFile) {
        do {
            try file.writer.write(contentsOf: chunk.data)
        } catch {
            let landed = landedBytes(of: chunk, in: file)
            closeCurrent()
            dropUnlanded(chunk, records: records, landed: landed)
            linesDropped(at: "write", error)
            separatorOwed = true
            return
        }
        separatorOwed = false
        launchLineOwed = false
        clearDropped()
        current?.size += chunk.data.count
        if let full = current, isFull(full.size) {
            rotate(full)
        }
    }

    private func landedBytes(of chunk: Chunk, in file: OpenFile) -> Int {
        guard let end = errorConsole.attempt("seek", file.writer.seekToEnd) else {
            return 0
        }
        return min(max(Int(end) - file.size, 0), chunk.data.count)
    }

    private func dropUnlanded(_ chunk: Chunk, records: ArraySlice<Data>, landed: Int) {
        if let end = chunk.launchLineEnd, Self.isLanded(lineEnd: end, landed: landed) {
            launchLineOwed = false
        }
        if let end = chunk.reportEnd, Self.isLanded(lineEnd: end, landed: landed) {
            clearDropped()
        }
        var end = chunk.recordsStart
        var unlanded = records.count
        for line in records {
            end += line.count
            guard Self.isLanded(lineEnd: end, landed: landed) else {
                break
            }
            unlanded -= 1
        }
        droppedCount += unlanded
    }

    private func openFileIfNeeded() -> OpenFile? {
        if let current {
            if FileManager.default.fileExists(atPath: current.file.url.path) {
                return current
            }
            closeCurrent()
        }
        guard now() >= nextOpenAttempt else {
            return nil
        }
        let interval = signposter.beginInterval("log.startup")
        defer { signposter.endInterval("log.startup", interval) }
        do {
            try start()
            nextOpenAttempt = .distantPast
        } catch {
            openFailed(error)
        }
        return current
    }

    private func start() throws {
        let stored = try directory.files().map { try StoredFile(file: $0, size: directory.size(of: $0)) }
        if let newest = stored.last, !isFull(newest.size) {
            older = Array(stored.dropLast())
            try reopen(newest.file)
        } else {
            older = stored
            try openNewFile(sequence: (stored.last?.file.sequence ?? 0) + 1)
        }
        enforceQuota()
    }

    private func reopen(_ file: LogFile) throws {
        let lastByte = try directory.lastByte(of: file)
        try openCurrent(file)
        if let lastByte {
            separatorOwed = separatorOwed || lastByte != Byte.lineFeed
        } else {
            separatorOwed = false
        }
    }

    private func openNewFile(sequence: Int) throws {
        let file = try directory.create(sequence: sequence, now: LogRecord.time(of: now()))
        launchLineOwed = true
        separatorOwed = false
        try openCurrent(file)
    }

    private func openCurrent(_ file: LogFile) throws {
        let writer = try openWriter(file.url)
        let size = try writer.seekToEnd()
        current = OpenFile(file: file, writer: writer, size: Int(size))
    }

    private func rotate(_ full: OpenFile) {
        let interval = signposter.beginInterval("log.rotate")
        defer { signposter.endInterval("log.rotate", interval) }
        closeCurrent()
        older.append(StoredFile(file: full.file, size: full.size))
        do {
            try openNewFile(sequence: full.file.sequence + 1)
        } catch {
            openFailed(error)
            return
        }
        enforceQuota()
    }

    private func enforceQuota() {
        let interval = signposter.beginInterval("log.trim")
        defer { signposter.endInterval("log.trim", interval) }
        var total = totalSize()
        while total > quota, !older.isEmpty {
            total -= removeOldestFile()
        }
    }

    private func removeOldestFile() -> Int {
        let oldest = older.removeFirst()
        errorConsole.attempt("remove \(oldest.file.url.lastPathComponent)") { try directory.remove(oldest.file) }
        return oldest.size
    }

    private func removeAllFiles() {
        closeCurrent()
        older = []
        errorConsole.attempt("remove all", directory.removeAll)
    }

    private func totalSize() -> Int {
        return older.reduce(current?.size ?? 0) { $0 + $1.size }
    }

    private func closeCurrent() {
        if let current {
            errorConsole.attempt("close", current.writer.close)
        }
        current = nil
    }

    private func openFailed(_ error: Error) {
        linesDropped(at: "open", error)
        nextOpenAttempt = now().addingTimeInterval(Self.openRetryDelay)
    }

    private func linesDropped(at step: String, _ error: Error) {
        let reason = "\(step) \(error.codes)"
        addDropReason(reason)
        errorConsole.write(reason)
    }

    private func addDropReason(_ reason: String) {
        if !dropReasons.contains(reason) {
            dropReasons.append(reason)
        }
    }

    private func clearDropped() {
        droppedCount = 0
        dropReasons = []
    }

    private func isFull(_ size: Int) -> Bool {
        size >= fileLimit
    }

    private static func isLanded(lineEnd: Int, landed: Int) -> Bool {
        let contentEnd = lineEnd - 1
        return contentEnd <= landed
    }
}

private extension LogRecord {
    static func storeError(_ message: String, at date: Date) -> LogRecord {
        LogRecord(time: time(of: date), level: .error, category: LogCategory.loggerDatabase.rawValue, message: message)
    }
}

extension Error {
    var codes: String {
        let error = self as NSError
        var codes = "\(error.domain) \(error.code)"
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            codes += " / \(underlying.domain) \(underlying.code)"
        }
        return codes
    }
}

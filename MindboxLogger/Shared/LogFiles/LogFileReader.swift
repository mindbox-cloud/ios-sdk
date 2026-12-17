import Foundation

struct LogWindow {
    let firstLogTime: Int64?
    let lastLogTime: Int64?
    let lines: [LogLine]
    let isTruncated: Bool
}

struct LogFileReader {
    let directory: LogFileDirectory

    func window(from: Int64, to: Int64) -> LogWindow {
        window(of: WindowScan(from: from, to: to, lines: AllLines()))
    }

    func window(from: Int64, to: Int64, byteLimit: Int) -> LogWindow {
        window(of: WindowScan(from: from, to: to, lines: BudgetedLines(byteLimit: byteLimit)))
    }

    func first() -> LogRecord? {
        recordBounds().first?.record()
    }

    func last() -> LogRecord? {
        recordBounds().last?.record()
    }

    private func window<Lines>(of start: WindowScan<Lines>) -> LogWindow {
        var scan = start
        forEachLine { scan.add($0) }
        return scan.window()
    }

    private func recordBounds() -> RecordBounds {
        var bounds = RecordBounds()
        forEachLine { bounds.add($0) }
        return bounds
    }

    private func forEachLine(_ visit: (ScannedLine) -> Void) {
        var index = 0
        for file in directory.files() {
            guard let content = try? Data(contentsOf: file.url) else {
                continue
            }
            content.withUnsafeBytes { bytes in
                var start = 0
                while start < bytes.count {
                    let end = Self.lineEnd(in: bytes, from: start)
                    if let line = ScannedLine(start..<end, of: content, bytes: bytes, index: index) {
                        visit(line)
                    }
                    index += 1
                    start = end + 1
                }
            }
        }
    }

    private static func lineEnd(in bytes: UnsafeRawBufferPointer, from start: Int) -> Int {
        guard let base = bytes.baseAddress,
              let found = memchr(base + start, Int32(Byte.lineFeed), bytes.count - start) else {
            return bytes.count
        }
        return base.distance(to: UnsafeRawPointer(found))
    }
}

private struct ScannedLine {
    enum Kind {
        case record
        case launch
    }

    let time: Int64
    let kind: Kind
    let index: Int
    private let source: Data
    private let range: Range<Int>

    init?(_ range: Range<Int>, of source: Data, bytes: UnsafeRawBufferPointer, index: Int) {
        let line = UnsafeRawBufferPointer(rebasing: bytes[range])
        if let peeked = LogLine.peek(line) {
            time = peeked.time
            kind = peeked.isLaunch ? .launch : .record
        } else {
            switch LogLine.decode(line) {
            case let .record(record)?:
                time = record.time
                kind = .record
            case let .launch(launchTime, _)?:
                time = launchTime
                kind = .launch
            case nil:
                return nil
            }
        }
        self.index = index
        self.source = source
        self.range = range
    }

    func decoded() -> LogLine? {
        source.withUnsafeBytes { LogLine.decode(UnsafeRawBufferPointer(rebasing: $0[range])) }
    }

    func record() -> LogRecord? {
        guard case let .record(record)? = decoded() else {
            return nil
        }
        return record
    }

    var key: LineKey {
        LineKey(time: time, index: index)
    }
}

private struct RecordBounds {
    private(set) var first: ScannedLine?
    private(set) var last: ScannedLine?

    mutating func add(_ line: ScannedLine) {
        guard line.kind == .record else {
            return
        }
        if first.map({ line.key < $0.key }) ?? true {
            first = line
        }
        if last.map({ line.key > $0.key }) ?? true {
            last = line
        }
    }
}

private struct LineKey: Comparable {
    static let beforeEveryLine = LineKey(time: .min, index: .min)

    let time: Int64
    let index: Int

    static func < (lhs: LineKey, rhs: LineKey) -> Bool {
        (lhs.time, lhs.index) < (rhs.time, rhs.index)
    }
}

private struct WindowEntry {
    let key: LineKey
    let line: LogLine
}

private protocol WindowLines {
    var isTruncated: Bool { get }
    mutating func add(_ entry: WindowEntry)
    func sorted() -> [LogLine]
}

private struct AllLines: WindowLines {
    let isTruncated = false
    private var entries: [WindowEntry] = []

    mutating func add(_ entry: WindowEntry) {
        entries.append(entry)
    }

    func sorted() -> [LogLine] {
        entries.sorted { $0.key < $1.key }.map(\.line)
    }
}

private struct BudgetedLines: WindowLines {
    private struct Kept {
        let entry: WindowEntry
        let size: Int
    }

    private let byteLimit: Int
    private var heap: [Kept] = []
    private var keptBytes = 0
    private var cutoff: LineKey?

    init(byteLimit: Int) {
        self.byteLimit = byteLimit
    }

    var isTruncated: Bool {
        cutoff != nil
    }

    mutating func add(_ entry: WindowEntry) {
        if let cutoff, cutoff < entry.key {
            return
        }
        let kept = Kept(entry: entry, size: entry.line.exportLine.utf8.count)
        push(kept)
        keptBytes += kept.size
        while keptBytes > byteLimit, let latest = popLatest() {
            keptBytes -= latest.size
            cutoff = latest.entry.key
        }
    }

    func sorted() -> [LogLine] {
        heap.sorted { $0.entry.key < $1.entry.key }.map(\.entry.line)
    }

    private mutating func push(_ kept: Kept) {
        heap.append(kept)
        var child = heap.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard isEarlier(parent, than: child) else {
                return
            }
            heap.swapAt(parent, child)
            child = parent
        }
    }

    private mutating func popLatest() -> Kept? {
        guard !heap.isEmpty else {
            return nil
        }
        heap.swapAt(0, heap.count - 1)
        let latest = heap.removeLast()
        var parent = 0
        while true {
            let left = 2 * parent + 1
            var later = parent
            if left < heap.count && isEarlier(later, than: left) {
                later = left
            }
            if left + 1 < heap.count && isEarlier(later, than: left + 1) {
                later = left + 1
            }
            guard later != parent else {
                return latest
            }
            heap.swapAt(parent, later)
            parent = later
        }
    }

    private func isEarlier(_ index: Int, than other: Int) -> Bool {
        heap[index].entry.key < heap[other].entry.key
    }
}

private struct WindowScan<Lines: WindowLines> {
    private let from: Int64
    private let to: Int64
    private var lines: Lines
    private var firstLogTime: Int64?
    private var lastLogTime: Int64?
    private var containsRecord = false
    private var coveringLaunch: (time: Int64, line: LogLine?)?
    private var shownLaunches = Set<String>()
    private var launchesAtFrom: [(id: String, entry: WindowEntry)] = []

    init(from: Int64, to: Int64, lines: Lines) {
        self.from = from
        self.to = to
        self.lines = lines
    }

    mutating func add(_ line: ScannedLine) {
        var decoded: LogLine?
        if from <= line.time && line.time <= to {
            guard let inWindow = line.decoded() else {
                return
            }
            addToWindow(WindowEntry(key: line.key, line: inWindow))
            decoded = inWindow
        }
        if line.kind == .record {
            firstLogTime = min(firstLogTime ?? line.time, line.time)
            lastLogTime = max(lastLogTime ?? line.time, line.time)
        }
        if line.kind == .launch && line.time <= from && coveringLaunch.map({ line.time >= $0.time }) ?? true {
            coveringLaunch = (line.time, decoded ?? line.decoded())
        }
    }

    mutating func window() -> LogWindow {
        if let line = coveringLaunch?.line, case let .launch(_, context) = line {
            shownLaunches.insert(context.id)
            lines.add(WindowEntry(key: .beforeEveryLine, line: line))
        }
        for launch in launchesAtFrom where shownLaunches.insert(launch.id).inserted {
            lines.add(launch.entry)
        }
        guard containsRecord else {
            return LogWindow(firstLogTime: firstLogTime, lastLogTime: lastLogTime, lines: [], isTruncated: false)
        }
        return LogWindow(firstLogTime: firstLogTime, lastLogTime: lastLogTime, lines: lines.sorted(), isTruncated: lines.isTruncated)
    }

    private mutating func addToWindow(_ entry: WindowEntry) {
        switch entry.line {
        case .record:
            containsRecord = true
            lines.add(entry)
        case let .launch(_, context):
            if entry.key.time == from {
                launchesAtFrom.append((context.id, entry))
            } else if shownLaunches.insert(context.id).inserted {
                lines.add(entry)
            }
        }
    }
}

import Foundation
#if SWIFT_PACKAGE
import SDKVersionProvider
#endif

struct LogRecord: Equatable {
    let time: Int64
    let level: LogLevel
    let category: String
    let message: String

    static func time(of date: Date) -> Int64 {
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded(.down)
        guard !milliseconds.isNaN else {
            return 0
        }
        return Int64(exactly: milliseconds) ?? (milliseconds < 0 ? .min : .max)
    }
}

struct LaunchContext: Equatable {
    let id: String
    let sdk: String
    let bundle: String
    let app: String
    let os: String
    let model: String

    static func current() -> LaunchContext {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return LaunchContext(
            id: UUID().uuidString,
            sdk: SDKVersionProvider.sdkVersion,
            bundle: Bundle.main.bundleIdentifier ?? "",
            app: "\(version) (\(build))",
            os: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
            model: machineIdentifier()
        )
    }

    private static func machineIdentifier() -> String {
        var system = utsname()
        uname(&system)
        let machine = system.machine
        return withUnsafePointer(to: machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: machine)) {
                String(cString: $0)
            }
        }
    }
}

private extension LogLevel {
    var name: String {
        switch self {
        case .debug:
            return "debug"
        case .info:
            return "info"
        case .default:
            return "default"
        case .error:
            return "error"
        case .fault:
            return "fault"
        case .none:
            return "none"
        }
    }

    init?(name: String) {
        guard let level = LogLevel.allCases.first(where: { $0.name == name }) else {
            return nil
        }
        self = level
    }
}

enum LogLine: Equatable {
    case record(LogRecord)
    case launch(time: Int64, LaunchContext)

    func encoded() -> Data {
        var writer = LineWriter()
        switch self {
        case let .record(record):
            writer.append(Layout.time)
            writer.append(String(record.time))
            writer.append(Layout.level)
            writer.appendString(record.level.name)
            writer.append(Layout.category)
            writer.appendString(record.category)
            writer.append(Layout.message)
            writer.appendString(record.message)
            writer.append(Layout.recordEnd)
        case let .launch(time, context):
            writer.append(Layout.time)
            writer.append(String(time))
            writer.append(Layout.launch)
            writer.appendString(context.id)
            writer.append(Layout.processAndSDK)
            writer.appendString(context.sdk)
            writer.append(Layout.bundle)
            writer.appendString(context.bundle)
            writer.append(Layout.app)
            writer.appendString(context.app)
            writer.append(Layout.os)
            writer.appendString(context.os)
            writer.append(Layout.model)
            writer.appendString(context.model)
            writer.append(Layout.launchEnd)
        }
        writer.append("\n")
        return Data(writer.bytes)
    }

    static func peek(_ line: UnsafeRawBufferPointer) -> (time: Int64, isLaunch: Bool)? {
        guard let tail = LineTail(line) else {
            return nil
        }
        var cursor = tail.rest
        if cursor.consume(Layout.level) {
            return cursor.endsWithClosedValue(openedBy: Layout.message, closedBy: Layout.recordEnd) ? (tail.time, false) : nil
        }
        if cursor.consume(Layout.launch) {
            return cursor.endsWithClosedValue(openedBy: Layout.model, closedBy: Layout.launchEnd) ? (tail.time, true) : nil
        }
        return nil
    }

    static func decode(_ line: UnsafeRawBufferPointer) -> LogLine? {
        decodeWrittenLayout(line) ?? decodeAnyLayout(line)
    }

    var exportLine: String {
        switch self {
        case let .record(record):
            return "\(Self.timestamp(of: record.time)) | \(record.level.name) | \(record.category) | \(record.message)"
        case let .launch(time, context):
            return "\(Self.timestamp(of: time)) | launch | sdk \(context.sdk), app \(context.app), iOS \(context.os), \(context.model)"
        }
    }

    private static func decodeWrittenLayout(_ line: UnsafeRawBufferPointer) -> LogLine? {
        guard let tail = LineTail(line) else {
            return nil
        }
        return decodeRecordTail(tail.rest, time: tail.time) ?? decodeLaunchTail(tail.rest, time: tail.time)
    }

    private static func decodeRecordTail(_ start: LineCursor, time: Int64) -> LogLine? {
        var cursor = start
        guard cursor.consume(Layout.level),
              let levelName = cursor.consumeString(),
              cursor.consume(Layout.category),
              let category = cursor.consumeString(),
              cursor.consume(Layout.message),
              let message = cursor.consumeString(),
              cursor.consume(Layout.recordEnd),
              cursor.isAtEnd else {
            return nil
        }
        return .record(LogRecord(time: time, level: LogLevel(name: levelName) ?? .debug, category: category, message: message))
    }

    private static func decodeLaunchTail(_ start: LineCursor, time: Int64) -> LogLine? {
        var cursor = start
        guard cursor.consume(Layout.launch),
              let id = cursor.consumeString(),
              cursor.consume(Layout.processAndSDK),
              let sdk = cursor.consumeString(),
              cursor.consume(Layout.bundle),
              let bundle = cursor.consumeString(),
              cursor.consume(Layout.app),
              let app = cursor.consumeString(),
              cursor.consume(Layout.os),
              let os = cursor.consumeString(),
              cursor.consume(Layout.model),
              let model = cursor.consumeString(),
              cursor.consume(Layout.launchEnd),
              cursor.isAtEnd else {
            return nil
        }
        return .launch(time: time, LaunchContext(id: id, sdk: sdk, bundle: bundle, app: app, os: os, model: model))
    }

    private static func decodeAnyLayout(_ line: UnsafeRawBufferPointer) -> LogLine? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              let time = object["time"] as? Int64 else {
            return nil
        }
        if let message = object["message"] as? String {
            let level = (object["level"] as? String).flatMap(LogLevel.init(name:)) ?? .debug
            let category = object["category"] as? String ?? LogCategory.general.rawValue
            return .record(LogRecord(time: time, level: level, category: category, message: message))
        }
        guard let launch = object["launch"] as? [String: Any] else {
            return nil
        }
        func field(_ key: String) -> String {
            launch[key] as? String ?? ""
        }
        return .launch(time: time, LaunchContext(
            id: field("id"),
            sdk: field("sdk"),
            bundle: field("bundle"),
            app: field("app"),
            os: field("os"),
            model: field("model")
        ))
    }

    private static func timestamp(of time: Int64) -> String {
        let (quotient, remainder) = time.quotientAndRemainder(dividingBy: 1000)
        let isBeforeWholeSecond = remainder < 0
        var seconds = time_t(isBeforeWholeSecond ? quotient - 1 : quotient)
        let milliseconds = isBeforeWholeSecond ? remainder + 1000 : remainder
        var parts = tm()
        gmtime_r(&seconds, &parts)
        let date = "\(padded(Int(parts.tm_year) + 1900, width: 4))-\(padded(Int(parts.tm_mon) + 1, width: 2))-\(padded(Int(parts.tm_mday), width: 2))"
        let clock = "\(padded(Int(parts.tm_hour), width: 2)):\(padded(Int(parts.tm_min), width: 2)):\(padded(Int(parts.tm_sec), width: 2))"
        return "\(date)T\(clock).\(padded(Int(milliseconds), width: 3))Z"
    }

    private static func padded(_ value: Int, width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

private enum Layout {
    static let time = "{\"time\":"
    static let level = ",\"level\":\""
    static let category = ",\"category\":\""
    static let message = ",\"message\":\""
    static let recordEnd = "}"
    static let launch = ",\"launch\":{\"format\":1,\"id\":\""
    static let processAndSDK = ",\"process\":\"app\",\"sdk\":\""
    static let bundle = ",\"bundle\":\""
    static let app = ",\"app\":\""
    static let os = ",\"os\":\""
    static let model = ",\"model\":\""
    static let launchEnd = "}}"
}

enum Byte {
    static let quote = UInt8(ascii: "\"")
    static let backslash = UInt8(ascii: "\\")
    static let lineFeed = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")
    static let tab = UInt8(ascii: "\t")
    static let comma = UInt8(ascii: ",")
    static let digitZero = UInt8(ascii: "0")
    static let digitNine = UInt8(ascii: "9")
    static let escapeLineFeed = UInt8(ascii: "n")
    static let escapeCarriageReturn = UInt8(ascii: "r")
    static let escapeTab = UInt8(ascii: "t")
    static let escapeUnicode = UInt8(ascii: "u")
    static let hexDigits = Array("0123456789ABCDEF".utf8)
    static let firstPrintable: UInt8 = 0x20
}

private struct LineWriter {
    var bytes: [UInt8] = []

    mutating func append(_ text: String) {
        bytes.append(contentsOf: text.utf8)
    }

    mutating func appendString(_ text: String) {
        for byte in text.utf8 {
            appendEscaped(byte)
        }
        bytes.append(Byte.quote)
    }

    private mutating func appendEscaped(_ byte: UInt8) {
        switch byte {
        case Byte.quote, Byte.backslash:
            bytes.append(Byte.backslash)
            bytes.append(byte)
        case Byte.lineFeed:
            bytes.append(contentsOf: [Byte.backslash, Byte.escapeLineFeed])
        case Byte.carriageReturn:
            bytes.append(contentsOf: [Byte.backslash, Byte.escapeCarriageReturn])
        case Byte.tab:
            bytes.append(contentsOf: [Byte.backslash, Byte.escapeTab])
        case 0..<Byte.firstPrintable:
            bytes.append(contentsOf: [Byte.backslash, Byte.escapeUnicode, Byte.digitZero, Byte.digitZero])
            bytes.append(Byte.hexDigits[Int(byte >> 4)])
            bytes.append(Byte.hexDigits[Int(byte & 0x0F)])
        default:
            bytes.append(byte)
        }
    }
}

private struct LineTail {
    let time: Int64
    let rest: LineCursor

    init?(_ line: UnsafeRawBufferPointer) {
        var cursor = LineCursor(bytes: line)
        guard cursor.consume(Layout.time), let time = cursor.consumeTime() else {
            return nil
        }
        self.time = time
        rest = cursor
    }
}

private struct LineCursor {
    private static let maxTimeDigits = 18

    let bytes: UnsafeRawBufferPointer
    private var position = 0

    init(bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
    }

    var isAtEnd: Bool {
        position == bytes.count
    }

    mutating func consume(_ literal: String) -> Bool {
        var next = position
        for byte in literal.utf8 {
            guard next < bytes.count, bytes[next] == byte else {
                return false
            }
            next += 1
        }
        position = next
        return true
    }

    mutating func consumeTime() -> Int64? {
        var next = position
        var value: Int64 = 0
        while next - position < Self.maxTimeDigits, next < bytes.count, let digit = Self.decimalValue(bytes[next]) {
            value = value * 10 + digit
            next += 1
        }
        guard next > position, next < bytes.count, bytes[next] == Byte.comma else {
            return nil
        }
        position = next
        return value
    }

    mutating func consumeString() -> String? {
        var next = position
        var content: [UInt8] = []
        while next < bytes.count {
            let byte = bytes[next]
            next += 1
            switch byte {
            case Byte.quote:
                guard let text = String(bytes: content, encoding: .utf8) else {
                    return nil
                }
                position = next
                return text
            case Byte.backslash:
                guard let unescaped = unescapedByte(at: &next) else {
                    return nil
                }
                content.append(unescaped)
            case 0..<Byte.firstPrintable:
                return nil
            default:
                content.append(byte)
            }
        }
        return nil
    }

    func endsWithClosedValue(openedBy opening: String, closedBy end: String) -> Bool {
        let quote = bytes.count - end.utf8.count - 1
        guard quote >= position,
              bytes[quote] == Byte.quote,
              bytes[(quote + 1)...].elementsEqual(end.utf8),
              !bytes[...quote].suffix(opening.utf8.count).elementsEqual(opening.utf8) else {
            return false
        }
        var escapes = 0
        while quote - escapes > position, bytes[quote - escapes - 1] == Byte.backslash {
            escapes += 1
        }
        return escapes.isMultiple(of: 2)
    }

    private static func decimalValue(_ byte: UInt8) -> Int64? {
        (Byte.digitZero...Byte.digitNine).contains(byte) ? Int64(byte - Byte.digitZero) : nil
    }

    private func unescapedByte(at index: inout Int) -> UInt8? {
        guard index < bytes.count else {
            return nil
        }
        let escape = bytes[index]
        index += 1
        switch escape {
        case Byte.quote, Byte.backslash:
            return escape
        case Byte.escapeLineFeed:
            return Byte.lineFeed
        case Byte.escapeCarriageReturn:
            return Byte.carriageReturn
        case Byte.escapeTab:
            return Byte.tab
        case Byte.escapeUnicode:
            return controlByte(at: &index)
        default:
            return nil
        }
    }

    private func controlByte(at index: inout Int) -> UInt8? {
        guard index + 4 <= bytes.count else {
            return nil
        }
        var value: UInt16 = 0
        for offset in 0..<4 {
            guard let digit = Byte.hexDigits.firstIndex(of: bytes[index + offset]) else {
                return nil
            }
            value = (value << 4) | UInt16(digit)
        }
        index += 4
        return value < UInt16(Byte.firstPrintable) ? UInt8(value) : nil
    }
}

import Foundation
@testable import MindboxLogger

final class RecordingLogConsole: LogConsole {

    struct Line: Equatable {
        let record: LogRecord
        let subsystem: String
    }

    @Locked private(set) var lines: [Line] = []

    func write(_ record: LogRecord, subsystem: String) {
        $lines.mutate { $0.append(Line(record: record, subsystem: subsystem)) }
    }
}

//
//  LogWriter.swift
//  Mindbox
//
//  Created by Maksim Kazachkov on 15.03.2021.
//  Copyright © 2021 Mindbox. All rights reserved.
//

import Foundation
import os

protocol LogConsole {
    func write(_ record: LogRecord, subsystem: String)
}

final class OSLogConsole: LogConsole {

    private struct Key: Hashable {
        let subsystem: String
        let category: String
    }

    private static let writerLimit = 64

    @Locked private var writers: [Key: OSLogWriter] = [:]

    func write(_ record: LogRecord, subsystem: String) {
        writer(subsystem: subsystem, category: record.category).writeMessage(record.message, logLevel: record.level)
    }

    func writer(subsystem: String, category: String) -> OSLogWriter {
        $writers.mutate { writers in
            let key = Key(subsystem: subsystem, category: category)
            if let writer = writers[key] {
                return writer
            }
            if writers.count >= Self.writerLimit {
                writers.removeAll()
            }
            let writer = OSLogWriter(subsystem: subsystem, category: category.capitalized)
            writers[key] = writer
            return writer
        }
    }
}

final class OSLogWriter {

    private let logger: os.Logger

    init(subsystem: String, category: String) {
        logger = os.Logger(subsystem: subsystem, category: category)
    }

    func writeMessage(_ message: String, logLevel: LogLevel) {
        logger.log(level: logLevel.asOSLogType, "\(message, privacy: .public)")
    }
}

fileprivate extension LogLevel {

    var asOSLogType: OSLogType {
        switch self {
        case .none:
            return .default
        case .debug:
            return .debug
        case .info:
            return .info
        case .default:
            return .default
        case .error:
            return .error
        case .fault:
            return .fault
        }
    }
}

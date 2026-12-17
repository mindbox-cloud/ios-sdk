//
//  MBLogger.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 02.02.2023.
//  Copyright © 2023 Mikhail Barilov. All rights reserved.
//

import Foundation

public class MBLogger {

    public static let shared = MBLogger(store: .shared)

    /**
     ### Levels:
     0. debug - 🪲
     1. info - ℹ️
     2. default - 💡
     3. error - ‼️
     4. fault - ⚠️
     5. none
     
     - Note: `.error` by default; `.none` for disable logging
     */
    public var logLevel: LogLevel = .error

    private let store: MBLogStore

    init(store: MBLogStore) {
        self.store = store
    }

    func log(level: LogLevel, message: String, date: Date, category: LogCategory, subsystem: String) {
        store.append(level: level, category: category, message: message, date: date, consoleSubsystem: logLevel <= level ? subsystem : nil)
    }

    /**
     Method to write log in Xcode debug output as well in Console.app.
     
     - Important:
     To filter SDK logs in _Console.app_ use __subsystem__:
     your bundle identifier which is defined by the CFBundleIdentifier key in the bundle’s information property list.
     
     - Warning:
     If sdk could't find your bundleID, your logs will be under
     subsystem __"cloud.Mindbox.UndefinedHostApplication"__
     
     - Parameters:
        - level: LogLevel of the log
        - message: Log message
        - fileName: By default it uses #file
        - line: By default it uses #line
        - funcName: By default it uses #function
     */
    public func log(
        level: LogLevel,
        message: String,
        fileName: String = #file,
        line: Int = #line,
        funcName: String = #function
    ) {
        let subsystem = Bundle.main.bundleIdentifier ?? "cloud.Mindbox.UndefinedHostApplication"
        Logger.common(message: message,
                      level: level,
                      category: .general,
                      subsystem: subsystem,
                      fileName: fileName,
                      line: line,
                      funcName: funcName)
    }
}

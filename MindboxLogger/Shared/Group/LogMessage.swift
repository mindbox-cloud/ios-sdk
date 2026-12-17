//
//  LogMessage.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 15.02.2023.
//

import Foundation

public struct LogMessage {
    public let timestamp: Date
    public let message: String
    public let level: LogLevel
    public let category: String
}

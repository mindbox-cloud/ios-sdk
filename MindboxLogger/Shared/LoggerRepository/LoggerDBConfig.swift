//
//  LoggerDBConfig.swift
//  MindboxLogger
//
//  Created by Sergei Semko on 9/11/25.
//  Copyright © 2025 Mindbox. All rights reserved.
//

import Foundation

public struct LoggerDBConfig {
    public let dbSizeLimitKB: Int

    public static let `default` = LoggerDBConfig(dbSizeLimitKB: 10_240)
}

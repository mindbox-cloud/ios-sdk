//
//  LogCategory.swift
//  Mindbox
//
//  Created by Maksim Kazachkov on 07.04.2021.
//  Copyright © 2021 Mindbox. All rights reserved.
//

import Foundation

public enum LogCategory: String, CaseIterable {

    case general
    case network
    case database
    case loggerDatabase
    case delivery
    case background
    case notification
    case pushTokenKeepalive
    case visit
    case migration
    case inAppMessages
    case webViewInAppMessages
    case appDelegate
    case embeddedBlocks
}

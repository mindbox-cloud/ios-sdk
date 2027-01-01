//
//  AppGroup.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing

enum AppGroup {
    static func removeDeliveryConfirmations() {
        #expect(throws: Never.self, "The SDK has left no delivery confirmations to remove") {
            let files = FileManager.default
            let name = try #require(Bundle.main.bundleIdentifier)
            let folder = try #require(files.containerURL(forSecurityApplicationGroupIdentifier: "group.cloud.Mindbox.\(name)"))
            try files.removeItem(at: folder.appending(path: "MindboxPushDeliveryConfirmations"))
        }
    }
}

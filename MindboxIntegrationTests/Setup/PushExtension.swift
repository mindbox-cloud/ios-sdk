//
//  PushExtension.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import UserNotifications
@_spi(Internal) @testable import MindboxNotifications

@MainActor
enum PushExtension {
    static func showPush(deliveredUrl: String) async throws {
        let content = UNMutableNotificationContent()
        content.userInfo = [
            "aps": ["alert": ["title": "Your code", "body": "1234"], "mutable-content": 1],
            "clickUrl": "https://example.com",
            "uniqueKey": "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b",
            "callbacks": ["deliveredUrl": deliveredUrl]
        ]
        let push = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let service = MindboxNotificationService()
        let tenMinutes: TimeInterval = 600
        service.deliveryConfirmer = PushDeliveryConfirmer(
            sender: PushDeliveryConfirmationSender(headers: PushDeliveryConfirmationHeaders.make(), timeout: tenMinutes),
            attemptInterval: 0
        )
        let _: Void = try await callback("the push") { done in
            service.didReceive(push) { @Sendable _ in done(()) }
        }
    }
}

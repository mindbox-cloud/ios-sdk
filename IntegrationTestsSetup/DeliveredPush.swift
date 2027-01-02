//
//  DeliveredPush.swift
//  IntegrationTestsSetup
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import UserNotifications

final class DeliveredPush: UNNotification {
    private var delivered: UNNotificationRequest?

    override var request: UNNotificationRequest { delivered ?? super.request }

    static func make(with content: UNNotificationContent) throws -> DeliveredPush {
        let push = try #require(DeliveredPush(coder: emptyArchive()))
        push.delivered = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        return push
    }
}

final class TappedPush: UNNotificationResponse {
    private var tapped: UNNotification?
    private var action = UNNotificationDefaultActionIdentifier

    override var notification: UNNotification { tapped ?? super.notification }
    override var actionIdentifier: String { action }

    static func make(with content: UNNotificationContent, action: String) throws -> TappedPush {
        let tap = try #require(TappedPush(coder: emptyArchive()))
        tap.tapped = try DeliveredPush.make(with: content)
        tap.action = action
        return tap
    }
}

private func emptyArchive() throws -> NSKeyedUnarchiver {
    let empty = try NSKeyedArchiver.archivedData(withRootObject: NSString(), requiringSecureCoding: true)
    return try NSKeyedUnarchiver(forReadingFrom: empty)
}

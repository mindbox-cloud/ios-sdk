//
//  ExpandedPush.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import UIKit
import UserNotificationsUI
import MindboxNotifications

@MainActor
struct ExpandedPush {
    struct Button: Equatable {
        let id: String
        let text: String
    }

    let buttons: [Button]
    let screen: UIImage

    init(_ content: UNNotificationContent, size: CGSize) throws {
        let screen = UIViewController()
        screen.view.frame = CGRect(origin: .zero, size: size)
        let system = ExtensionSystem()

        MindboxNotificationService().didReceive(
            notification: try DeliveredPush.make(with: content),
            viewController: screen,
            extensionContext: system
        )
        screen.view.layoutIfNeeded()

        buttons = system.notificationActions.map { Button(id: $0.identifier, text: $0.title) }
        self.screen = Self.picture(of: size) { screen.view.layer.render(in: $0.cgContext) }
    }

    static func picture(of size: CGSize, draw: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image(actions: draw)
    }
}

private final class ExtensionSystem: NSExtensionContext {
    private var actions: [UNNotificationAction] = []

    override var notificationActions: [UNNotificationAction] {
        get { actions }
        set { actions = newValue }
    }
}

private final class DeliveredPush: UNNotification {
    private var delivered: UNNotificationRequest?

    override var request: UNNotificationRequest { delivered ?? super.request }

    static func make(with content: UNNotificationContent) throws -> DeliveredPush {
        let empty = try NSKeyedArchiver.archivedData(withRootObject: NSString(), requiringSecureCoding: true)
        let push = try #require(DeliveredPush(coder: NSKeyedUnarchiver(forReadingFrom: empty)))
        push.delivered = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        return push
    }
}

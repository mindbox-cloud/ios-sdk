//
//  ServiceWithoutTimeLimit.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
@_spi(Internal) @testable import MindboxNotifications

extension MindboxNotificationService {
    static func withoutTimeLimit() -> MindboxNotificationService {
        let service = MindboxNotificationService()
        let tenMinutes: TimeInterval = 600
        service.deliveryConfirmer = PushDeliveryConfirmer(
            sender: PushDeliveryConfirmationSender(headers: PushDeliveryConfirmationHeaders.make(), timeout: tenMinutes),
            attemptInterval: tenMinutes
        )
        return service
    }
}

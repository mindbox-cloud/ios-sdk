//
//  PushDeliveryConfirmationAnswerTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: the answer to a status code", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmationAnswerTests {

    @Test("The status code decides whether the delivery is confirmed, refused or sent again", arguments: [
        (200, .delivered), (299, .delivered),
        (300, .rejected), (399, .rejected), (400, .rejected), (428, .rejected), (430, .rejected), (499, .rejected),
        (429, .throttled),
        (199, .failed), (500, .failed), (600, .failed), (nil, .failed)
    ] as [(Int?, PushDeliveryConfirmationAnswer)])
    func answer(code: Int?, expected: PushDeliveryConfirmationAnswer) {
        #expect(PushDeliveryConfirmationAnswer(statusCode: code) == expected)
    }
}

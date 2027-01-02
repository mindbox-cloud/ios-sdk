//
//  PushDeliveryConfirmationRedirectTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: redirect targets", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmationRedirectTests {

    private func confirmation(host: String) throws -> PushDeliveryConfirmation {
        PushDeliveryConfirmation(url: try #require(URL(string: "https://\(host)/delivered?id=42")), receivedAt: Date())
    }

    @Test("A redirect to http is not followed, the 3xx is the answer and the http host gets no request")
    func httpTargetIsNotFollowed() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .refusedRedirect(to: "http://\(target)/delivered?id=42"))

        let statusCode = await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host))

        #expect(statusCode == 302)
        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(PushDeliveryConfirmationStub.requests(to: target).isEmpty)
    }

    @Test("A redirect to https is followed")
    func httpsTargetIsFollowed() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(204))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(target)/delivered"))

        let statusCode = await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host))

        #expect(statusCode == 204)
        #expect(PushDeliveryConfirmationStub.requests(to: target).count == 1)
    }
}

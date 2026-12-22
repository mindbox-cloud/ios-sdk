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

    @Test("A redirect to http through the confirmer deletes the record after one attempt")
    func httpTargetDeletesRecord() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .refusedRedirect(to: "http://\(target)/delivered?id=42"))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(PushDeliveryConfirmationStub.requests(to: target).isEmpty)
        #expect(store.fileNames.isEmpty)
    }

    @Test("A redirect target with another scheme or no host is not followed", arguments: [
        "ftp://%@/delivered", "mailto:someone@example.com", "https:///delivered"
    ])
    func unsuitableTargetIsNotFollowed(location: String) async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .refusedRedirect(to: location.replacingOccurrences(of: "%@", with: target), status: 301))

        let statusCode = await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host))

        #expect(statusCode == 301)
        #expect(PushDeliveryConfirmationStub.requests(to: target).isEmpty)
    }

    @Test("A chain https, https, http follows the first hop and answers with the second hop")
    func chainEndingInHttp() async throws {
        let insecure = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let second = PushDeliveryConfirmationStub.makeHost(answering: .refusedRedirect(to: "http://\(insecure)/delivered", status: 303))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(second)/delivered"))

        let statusCode = await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host))

        #expect(statusCode == 303)
        #expect(PushDeliveryConfirmationStub.requests(to: second).count == 1)
        #expect(PushDeliveryConfirmationStub.requests(to: insecure).isEmpty)
    }

    @Test("A redirect to https is followed for 301 to 303 and 307, 308", arguments: [301, 302, 303, 307, 308])
    func httpsTargetIsFollowed(status: Int) async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(204))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(target)/delivered", status: status))

        let statusCode = await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host))

        #expect(statusCode == 204)
        #expect(PushDeliveryConfirmationStub.requests(to: target).count == 1)
    }

    @Test("A redirect loop ends without an answer within the time limit")
    func redirectLoopEndsWithoutAnswer() async throws {
        let first = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let second = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(first)/delivered", status: 307))
        PushDeliveryConfirmationStub.setAnswer(.redirect(to: "https://\(second)/delivered", status: 307), for: first)
        let started = Date()

        let statusCode = await PushDeliveryConfirmationSender.stubbed(timeout: 2).send(try confirmation(host: first))

        #expect(statusCode == nil)
        #expect(Date().timeIntervalSince(started) < 4)
        #expect(PushDeliveryConfirmationStub.requests(to: first).count + PushDeliveryConfirmationStub.requests(to: second).count > 2)
    }

    @Test("Only https with a host is an allowed address")
    func allowedAddress() throws {
        #expect(PushDeliveryConfirmation.isAllowedAddress(try #require(URL(string: "https://example.com/a"))))
        #expect(PushDeliveryConfirmation.isAllowedAddress(try #require(URL(string: "HTTPS://example.com"))))
        #expect(!PushDeliveryConfirmation.isAllowedAddress(try #require(URL(string: "http://example.com/a"))))
        #expect(!PushDeliveryConfirmation.isAllowedAddress(try #require(URL(string: "https:///a"))))
        #expect(!PushDeliveryConfirmation.isAllowedAddress(try #require(URL(string: "ftp://example.com/a"))))
        #expect(!PushDeliveryConfirmation.isAllowedAddress(try #require(URL(string: "mailto:a@example.com"))))
        #expect(!PushDeliveryConfirmation.isAllowedAddress(try #require(URL(string: "/relative"))))
        #expect(PushDeliveryConfirmation(deliveredUrl: "") == nil)
    }
}

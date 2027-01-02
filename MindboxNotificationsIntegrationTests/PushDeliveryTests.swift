//
//  PushDeliveryTests.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Synchronization
import Testing
import UIKit
import MindboxNotifications

@MainActor
@Suite("Delivery of a push", .tags(.notifications))
struct PushDeliveryTests {
    enum Extension {
        case showsWithSDK
        case showsByItself
    }

    private static let picture = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { _ in }

    private let server = PushServer()

    @Test("A push waits for the server to answer its delivery, also when its picture is here already", arguments: [
        (.showsWithSDK, false),
        (.showsWithSDK, true),
        (.showsByItself, false)
    ] as [(Extension, Bool)])
    func pushWaitsForTheDelivery(in pushExtension: Extension, hasPicture: Bool) async throws {
        server.answer(Push.picturePath, with: .data(Self.picture))
        server.answer(Push.deliveredPath, with: .status(200))
        server.holdAnswers(to: Push.deliveredPath)
        let push = try hasPicture
            ? Push.withPicture(from: server, callbacks: #"{"deliveredUrl": "https://\#(server.host)\#(Push.deliveredPath)"}"#)
            : Push.withDeliveredUrl(to: server)

        async let isAnsweredWhenShown = show(push, by: pushExtension) { [server] in server.hasAnswered(Push.deliveredPath) }
        try await server.waitForRequest(to: Push.deliveredPath)
        if hasPicture {
            try await server.waitForRequest(to: Push.picturePath)
        }
        try await showPushWithPictureOnly()
        server.releaseAnswers(to: Push.deliveredPath)

        #expect(try await isAnsweredWhenShown)
    }

    @Test("The server learns that a push has come, with the time since then, the SDK and the phone")
    func deliveryReachesTheServer() async throws {
        server.answer(Push.deliveredPath, with: .status(200))

        let cameAt = Date()
        try await show(.withDeliveredUrl(to: server), by: .showsWithSDK) {}
        let passed = (Date().timeIntervalSince(cameAt) * 1000).rounded(.up)

        let delivery = try #require(server.requests(to: Push.deliveredPath).first)
        #expect(delivery.httpMethod == "POST")
        #expect(delivery.httpBody == Data("{}".utf8))
        let address = try #require(delivery.url?.absoluteString.split(separator: "?dateTimeOffset="))
        #expect(address.first.map(String.init) == "https://\(server.host)\(Push.deliveredPath)")
        let sinceItCame = try #require(address.last.flatMap { Double($0) })
        #expect((0...passed).contains(sinceItCame))
        #expect(delivery.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=utf-8")
        #expect(delivery.value(forHTTPHeaderField: "Mindbox-Integration") == "iOS-SDK")
        let version = try #require(delivery.value(forHTTPHeaderField: "Mindbox-Integration-Version"))
        #expect(version.contains(/^\d+\.\d+\.\d+/))
        let sdkAndPhone = try #require(delivery.value(forHTTPHeaderField: "User-Agent"))
        #expect(sdkAndPhone.hasPrefix("mindbox.sdk/\(version) (\(UIDevice.current.systemName) \(UIDevice.current.systemVersion); "))
        #expect(!sdkAndPhone.contains("; )"))
        let app = try #require(Bundle.main.infoDictionary)
        let name = try #require(app["CFBundleIdentifier"] as? String)
        let appVersion = try #require(app["CFBundleShortVersionString"] as? String)
        #expect(sdkAndPhone.hasSuffix(") \(name)/\(appVersion)"))
    }

    @Test("A delivery the server refuses does not hold the push and is not repeated")
    func refusedDeliveryDoesNotHoldThePush() async throws {
        server.answer(Push.deliveredPath, with: .status(404))

        try await show(.withDeliveredUrl(to: server), by: .showsWithSDK) {}

        #expect(server.requests(to: Push.deliveredPath).count == 1)
    }

    @Test("A push with no delivery to confirm is shown with its picture, and the app's own extension is not left waiting", arguments: [
        "null",
        #"{"deliveredUrl": null}"#,
        #"{"deliveredUrl": 42}"#,
        #"{"deliveredUrl": "http://HOST/mp/t/delivered/3f2a9c1e7b4d4e8a9c215d6e7f809a1b/2.qMjTNn8hlmWKRxOeZc3kLA"}"#
    ])
    func pushWithoutDeliveryIsShown(callbacks: String) async throws {
        server.answer(Push.picturePath, with: .data(Self.picture))
        server.answer(Push.deliveredPath, with: .status(200))
        let push = try Push.withPicture(from: server, callbacks: callbacks.replacing("HOST", with: server.host))

        let shown = try await callback("the push") { done in
            MindboxNotificationService().didReceive(push.request) { @Sendable content in done(ShownPush(content)) }
        }
        try await show(push, by: .showsByItself) {}

        #expect(shown.pictures == [Self.picture])
        #expect(server.requests(to: Push.deliveredPath).isEmpty)
    }

    @Test("A push the app's own extension confirms and then shows with the SDK is confirmed once, and each call is answered once")
    func pushIsConfirmedOnce() async throws {
        server.answer(Push.deliveredPath, with: .status(200))
        let push = try Push.withDeliveredUrl(to: server)
        let answers = Mutex(0)

        for pushExtension in [Extension.showsByItself, .showsWithSDK, .showsByItself] {
            try await show(push, by: pushExtension) { answers.withLock { $0 += 1 } }
        }

        #expect(answers.withLock { $0 } == 3)
        #expect(server.requests(to: Push.deliveredPath).count == 1)
    }

    @Test("Two pushes are confirmed each, also when one replaces the other or both have the same address", arguments: [
        (ids: ["order-42", "order-42"], paths: [Push.deliveredPath, "/mp/t/delivered/0c8d1f3e52a74b198f6d7e94b2a1c35f/2.qMjTNn8hlmWKRxOeZc3kLA"], requests: [1, 1]),
        (ids: ["order-42", "order-43"], paths: [Push.deliveredPath, Push.deliveredPath], requests: [2, 2])
    ])
    func eachPushIsConfirmed(ids: [String], paths: [String], requests: [Int]) async throws {
        for (id, path) in zip(ids, paths) {
            server.answer(path, with: .status(200))
            try await show(.withDeliveredUrl(to: server, path: path, id: "\(id) on \(server.host)"), by: .showsWithSDK) {}
        }

        #expect(paths.map { server.requests(to: $0).count } == requests)
    }

    @Test("An extension in Objective-C can confirm a delivery")
    func deliveryIsConfirmedFromObjectiveC() {
        #expect(MindboxNotificationService().responds(to: NSSelectorFromString("pushDelivered:completion:")))
    }

    private func show<Value: Sendable>(
        _ push: Push,
        by pushExtension: Extension,
        then result: @escaping @Sendable () -> Value
    ) async throws -> Value {
        let service = MindboxNotificationService.withoutTimeLimit()
        return try await callback("the push") { done in
            let shown = { @Sendable in done(result()) }
            switch pushExtension {
            case .showsWithSDK: service.didReceive(push.request) { @Sendable _ in shown() }
            case .showsByItself: service.pushDelivered(push.request, completion: shown)
            }
        }
    }

    private func showPushWithPictureOnly() async throws {
        let server = PushServer()
        server.answer(Push.picturePath, with: .data(Self.picture))
        try await show(.withPicture(from: server), by: .showsWithSDK) {}
    }
}

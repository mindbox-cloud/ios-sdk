//
//  DynamicParamsReadyLogTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 18.12.2026.
//  Copyright © 2026 Mindbox.
//

import Testing
import UIKit
@_spi(Internal) @testable import Mindbox

@MainActor
@Suite("The ready answer log of a by-url in-app")
final class DynamicParamsReadyLogTests {

    private let facade = ReadyLogFacadeSpy()
    private var retained: TransparentView?

    init() {
        TestConfiguration.configure()
    }

    private func makeView(logsLengthOnly: Bool) -> TransparentView {
        let view = TransparentView(frame: .zero,
                                   params: [:],
                                   userAgent: "",
                                   operation: nil,
                                   inAppId: "inapp-1",
                                   tags: nil,
                                   actionRegistry: WebBridgeActionRegistry(handlers: []),
                                   noCacheRetryPolicy: WebViewNoCacheRetryPolicy { true })
        view.facade = facade
        view.logsParamsLengthOnly = logsLengthOnly
        retained = view
        return view
    }

    @Test("The ready response of a by-url layer is logged with the payload length only")
    func readyResponseLogsLengthOnly() {
        let view = makeView(logsLengthOnly: true)

        view.send(BridgeMessage(type: .response, action: .ready, payload: .string("{}")))

        #expect(facade.sent.map(\.logsPayloadLengthOnly) == [true])
    }

    @Test("Other messages of a by-url layer are logged as before")
    func otherMessagesAreLoggedAsBefore() {
        let view = makeView(logsLengthOnly: true)

        view.send(BridgeMessage(type: .request, action: .ready, payload: .string("{}")))
        view.send(BridgeMessage(type: .response, action: .syncOperation, payload: .string("{}")))

        #expect(facade.sent.map(\.logsPayloadLengthOnly) == [false, false])
    }

    @Test("A layer without a by-url strategy logs the ready response as before")
    func readyResponseWithoutStrategy() {
        let view = makeView(logsLengthOnly: false)

        view.send(BridgeMessage(type: .response, action: .ready, payload: .string("{}")))

        #expect(facade.sent.map(\.logsPayloadLengthOnly) == [false])
    }
}

final class ReadyLogFacadeSpy: InappWebViewFacadeProtocol {
    var logsParamsLengthOnly = false
    private(set) var sent: [BridgeMessage] = []

    func makeView() -> UIView { UIView() }
    func loadHTML(baseUrl: String, contentUrl: String, onFailure: @escaping () -> Void) {}
    func applyViewSettings(scrollViewDelegate: UIScrollViewDelegate?) {}
    func cleanWebView() {}
    func endShow() {}
    func makeStartPayload(_ completion: @escaping (JSONValue) -> Void) { completion(.string("{}")) }
    func sendToJS(_ message: BridgeMessage) { sent.append(message) }
    func evaluateJavaScript(_ script: String, completion: @escaping (Result<Any?, Error>) -> Void) { completion(.success(false)) }
    func setBridgeMessageDelegate(_ delegate: WebBridgeMessageDelegate?) {}
    func setNavigationDelegate(_ delegate: WebBridgeNavigationDelegate?) {}
    func sendInitDataUpdated(params: [String: JSONValue]) {}
    func retryContentLoadBypassingCache(failedURL: String?, onPurgeOutcome: @escaping (_ didRemoveAnything: Bool) -> Void) {}
    func releaseRetainedContent() {}
}

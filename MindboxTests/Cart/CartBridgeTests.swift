//
//  CartBridgeTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import Mindbox

@Suite("Cart over the web bridge", .tags(.webView), .serialized)
@MainActor
struct CartBridgeTests {

    private let items = #"[{"product":{"ids":{"website":"1"}},"count":2}]"#
    private let itemsWithNulls = #"[{"count":2,"priceOfLine":null,"product":{"ids":{"website":"1","x":null}}}]"#
    private let itemsWithoutNulls = #"[{"count":2,"product":{"ids":{"website":"1"}}}]"#

    private func startPayload(of facade: MindboxWebViewFacade) async throws -> [String: JSONValue] {
        let payload = await withCheckedContinuation { continuation in
            facade.makeStartPayload { continuation.resume(returning: $0) }
        }
        return try decodePayload(payload)
    }

    private func decodePayload(_ payload: JSONValue?) throws -> [String: JSONValue] {
        guard case .string(let json)? = payload else { throw CartBridgeTestError.payloadIsNotAString }
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
    }

    private func cartChanges(in webView: CartSpyWebView) -> [BridgeMessage] {
        webView.sentMessages.filter { $0.action == "cart.changed" }
    }

    private enum CartBridgeTestError: Error {
        case payloadIsNotAString
    }

    // MARK: - ready

    @Test("The ready answer carries the stored cart")
    func startPayloadCarriesTheStoredCart() async throws {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        await bed.settle()

        try await withCartService(bed.service) {
            let payload = try await startPayload(of: makeCartFacade().facade)

            #expect(payload["cart"] == CartTestBed.json(items))
        }
    }

    @Test("The ready answer carries an empty array when nothing is stored")
    func startPayloadCarriesEmptyArrayWithoutACart() async throws {
        let bed = CartTestBed()

        try await withCartService(bed.service) {
            let payload = try await startPayload(of: makeCartFacade().facade)

            #expect(payload["cart"] == .array([]))
        }
    }

    @Test("A layer parameter called cart does not override the cart")
    func customParamCannotOverrideTheCart() async throws {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        await bed.settle()

        try await withCartService(bed.service) {
            let payload = try await startPayload(of: makeCartFacade(params: ["cart": .string("from-the-layer")]).facade)

            #expect(payload["cart"] == CartTestBed.json(items))
        }
    }

    @Test("A layer parameter called cart does not override an empty cart either")
    func customParamCannotOverrideAnEmptyCart() async throws {
        let bed = CartTestBed()

        try await withCartService(bed.service) {
            let payload = try await startPayload(of: makeCartFacade(params: ["cart": .array([.int(1)])]).facade)

            #expect(payload["cart"] == .array([]))
        }
    }

    @Test("Null fields never reach the ready answer")
    func readyAnswerHasNoNullFields() async throws {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(itemsWithNulls))
        await bed.settle()

        try await withCartService(bed.service) {
            let payload = try await startPayload(of: makeCartFacade().facade)

            #expect(payload["cart"] == CartTestBed.json(itemsWithoutNulls))
        }
    }

    @Test("The modal in-app answers ready with the cart")
    func modalInAppReadyAnswerHasTheCart() async throws {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        await bed.settle()

        try await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade()
            let view = TransparentView(frame: .zero,
                                       params: [:],
                                       userAgent: "",
                                       operation: nil,
                                       inAppId: "inapp-cart",
                                       tags: nil,
                                       actionRegistry: WebBridgeActionRegistry(handlers: [ReadyActionHandler()]))
            view.facade = facade
            view.webPageRegistry = bed.registry

            view.webBridge(facade.bridge, didReceiveBridgeMessage: .request(.ready))
            await pollUntilSent(webView) { $0.contains { $0.action == "ready" } }

            let answer = try #require(webView.sentMessages.first { $0.action == "ready" })
            #expect(answer.type == .response)
            #expect(try decodePayload(answer.payload)["cart"] == CartTestBed.json(items))
        }
    }

    @Test("The embedded block answers ready with the cart")
    func embeddedBlockReadyAnswerHasTheCart() async throws {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        await bed.settle()

        try await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade(params: ["cart": .string("from-the-layer")])
            let page = makeBlockPage(facade: facade, registry: bed.registry, handlers: [ReadyActionHandler()])

            page.webBridge(facade.bridge, didReceiveBridgeMessage: .request(.ready))
            await pollUntilSent(webView) { $0.contains { $0.action == "ready" } }

            let answer = try #require(webView.sentMessages.first { $0.action == "ready" })
            #expect(try decodePayload(answer.payload)["cart"] == CartTestBed.json(items))
        }
    }

    // MARK: - initDataUpdated

    @Test("initDataUpdated does not carry the cart")
    func initDataUpdatedHasNoCart() async throws {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        await bed.settle()

        try await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade(params: ["stories": .string("old")])

            facade.sendInitDataUpdated(params: ["stories": .string("fresh")])
            await pollUntilSent(webView) { $0.contains { $0.action == "initDataUpdated" } }

            let update = try #require(webView.sentMessages.first { $0.action == "initDataUpdated" })
            let payload = try decodePayload(update.payload)
            #expect(payload["cart"] == nil)
            #expect(payload["stories"] == .string("fresh"))
        }
    }

    // MARK: - cart.changed

    @Test("A page that registered gets cart.changed as a native request with the cart payload")
    func registeredPageGetsCartChanged() async throws {
        let bed = CartTestBed()

        try await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade()
            let page = makeBlockPage(facade: facade, registry: bed.registry, handlers: [ReadyActionHandler()])
            page.webBridge(facade.bridge, didReceiveBridgeMessage: .request(.ready))

            bed.call(CartTestBed.body(itemsWithNulls))
            await bed.settle()

            let change = try #require(cartChanges(in: webView).first)
            #expect(change.type == .request)
            #expect(change.payloadObject == ["cart": CartTestBed.json(itemsWithoutNulls)])
        }
    }

    @Test("A page that never sent ready does not get cart.changed")
    func unregisteredPageGetsNothing() async {
        let bed = CartTestBed()

        await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade()
            _ = makeBlockPage(facade: facade, registry: bed.registry, handlers: [ReadyActionHandler()])

            bed.call(CartTestBed.body(items))
            await bed.settle()

            #expect(cartChanges(in: webView).isEmpty)
        }
    }

    @Test("The same cart written twice reaches the page twice")
    func pageGetsEveryChangeEvenWhenTheCartIsTheSame() async throws {
        let bed = CartTestBed()

        try await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade()
            let page = makeBlockPage(facade: facade, registry: bed.registry, handlers: [ReadyActionHandler()])
            page.webBridge(facade.bridge, didReceiveBridgeMessage: .request(.ready))

            bed.call(CartTestBed.body(items))
            bed.call(CartTestBed.body(items))
            await bed.settle()

            #expect(cartChanges(in: webView).count == 2)
        }
    }

    // MARK: - Operations sent by a page

    @Test("An async operation sent by a page changes the cart and the page itself hears about it", arguments: [BridgeMessage.Action.asyncOperation, .syncOperation])
    func operationFromTheEmbeddedBlockPageIsIntercepted(action: BridgeMessage.Action) async throws {
        let bed = CartTestBed()

        try await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade()
            let handler = makeCartOperationHandler(cartService: bed.service)
            let page = makeBlockPage(facade: facade, registry: bed.registry, handlers: [ReadyActionHandler(), handler])
            page.webBridge(facade.bridge, didReceiveBridgeMessage: .request(.ready))

            page.webBridge(facade.bridge, didReceiveBridgeMessage: cartOperationRequest(action, productList: CartTestBed.json(itemsWithNulls)))
            await bed.settle()

            #expect(bed.storedCart == CartTestBed.json(itemsWithoutNulls))
            let change = try #require(cartChanges(in: webView).first)
            #expect(change.payloadObject == ["cart": CartTestBed.json(itemsWithoutNulls)])
        }
    }

    @Test("An operation sent by a modal in-app page is intercepted and the page hears about it", arguments: [BridgeMessage.Action.asyncOperation, .syncOperation])
    func operationFromTheModalPageIsIntercepted(action: BridgeMessage.Action) async throws {
        let bed = CartTestBed()

        try await withCartService(bed.service) {
            let (facade, webView) = makeCartFacade()
            let handler = makeCartOperationHandler(cartService: bed.service)
            let view = TransparentView(frame: .zero,
                                       params: [:],
                                       userAgent: "",
                                       operation: nil,
                                       inAppId: "inapp-cart",
                                       tags: nil,
                                       actionRegistry: WebBridgeActionRegistry(handlers: [ReadyActionHandler(), handler]))
            view.facade = facade
            view.webPageRegistry = bed.registry
            view.webBridge(facade.bridge, didReceiveBridgeMessage: .request(.ready))

            view.webBridge(facade.bridge, didReceiveBridgeMessage: cartOperationRequest(action, productList: CartTestBed.json(items)))
            await bed.settle()
            await pollUntilSent(webView) { _ in !cartChanges(in: webView).isEmpty }

            #expect(bed.storedCart == CartTestBed.json(items))
            #expect(cartChanges(in: webView).count == 1)
        }
    }

    @Test("A page operation under another name leaves the cart alone")
    func pageOperationUnderAnotherNameChangesNothing() async {
        let bed = CartTestBed()
        let handler = makeCartOperationHandler(cartService: bed.service)
        let host = HostSpy()

        handler.handle(cartOperationRequest(.asyncOperation, name: "Other.Operation", productList: CartTestBed.json(items)), host: host)
        await bed.settle()

        #expect(bed.storedCart == nil)
        #expect(bed.page.received.isEmpty)
    }

    @Test("The cart is stored before a sync operation is answered and does not wait for the server")
    func syncOperationCartDoesNotWaitForTheServer() async {
        let bed = CartTestBed()
        let events = CartHeldEventRepository()
        let handler = makeCartOperationHandler(cartService: bed.service, events: events)
        let host = HostSpy()

        handler.handle(cartOperationRequest(.syncOperation, productList: CartTestBed.json(items)), host: host)
        await bed.settle()

        #expect(events.sentRaw.count == 1, "the request is still in flight")
        #expect(host.sent.isEmpty)
        #expect(bed.storedCart == CartTestBed.json(items))
    }

    @Test("A sync operation the server rejects still changes the cart")
    func failedSyncOperationStillChangesTheCart() async {
        let bed = CartTestBed()
        let events = CartHeldEventRepository()
        let handler = makeCartOperationHandler(cartService: bed.service, events: events)
        let host = HostSpy()

        handler.handle(cartOperationRequest(.syncOperation, productList: CartTestBed.json(items)), host: host)
        events.answer(.failure(.connectionError))
        await drainMainQueue(until: { !host.sent.isEmpty })
        await bed.settle()

        #expect(host.sent.first?.type == .error)
        #expect(bed.storedCart == CartTestBed.json(items))
    }

    @Test("An async operation whose queueing fails still changes the cart")
    func asyncOperationCartIsStoredWithoutTheNetwork() async {
        let bed = CartTestBed()
        let events = CartHeldEventRepository()
        let handler = makeCartOperationHandler(cartService: bed.service, events: events)
        let host = HostSpy()

        handler.handle(cartOperationRequest(.asyncOperation, productList: CartTestBed.json(items)), host: host)
        await bed.settle()

        #expect(events.sentRaw.isEmpty)
        #expect(bed.storedCart == CartTestBed.json(items))
    }

    // MARK: - Helpers

    private func makeBlockPage(facade: MindboxWebViewFacade,
                               registry: MindboxWebPageRegistry,
                               handlers: [WebBridgeActionHandler]) -> EmbeddedBlockWebViewPage {
        let content = EmbeddedBlockWebContent(inAppId: "block-cart",
                                              baseUrl: "https://inapp.local/",
                                              contentUrl: "https://inapp.local/block.html",
                                              frequency: nil,
                                              tags: nil,
                                              params: [:])
        return EmbeddedBlockWebViewPage(content: content,
                                        facade: facade,
                                        registry: registry,
                                        actionRegistry: WebBridgeActionRegistry(handlers: handlers))
    }

    private func pollUntilSent(_ webView: CartSpyWebView, _ condition: ([BridgeMessage]) -> Bool) async {
        _ = await pollUntil(value: { webView.sentMessages }, condition: condition)
    }
}

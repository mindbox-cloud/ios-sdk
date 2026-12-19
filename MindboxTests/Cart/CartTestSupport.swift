//
//  CartTestSupport.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import WebKit
@_spi(Internal) @testable import Mindbox

final class CartTestBed {

    let storage: MockPersistenceStorage
    let registry = MindboxWebPageRegistry()
    let page = WebPageSpy()
    let service: CartService
    private let logBook = LogBook()

    var logs: [String] { logBook.messages }

    init(storage: MockPersistenceStorage = MockPersistenceStorage(), setCartName: String? = "SetCart") {
        self.storage = storage
        let logBook = logBook
        service = CartService(persistenceStorage: storage, webPageRegistry: registry, log: { message, _ in logBook.add(message) })
        registry.register(page)
        if let setCartName {
            service.configDidConclude(setCartOperationName: setCartName)
        }
    }

    func call(_ body: String) {
        call("SetCart", body)
    }

    func call(_ name: String, _ body: String) {
        service.handleOperation(name: name, body: body, callNumber: service.nextCallNumber())
    }

    func settle() async {
        _ = service.currentCartJSON()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    var storedCart: JSONValue? {
        storage.cart.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    var broadcastCarts: [JSONValue] {
        page.received.compactMap { received in
            guard received.action == .cartChanged, case .object(let payload) = received.payload else { return nil }
            return payload["cart"]
        }
    }

    static func body(_ productList: String) -> String {
        "{\"productList\":\(productList)}"
    }

    static func json(_ text: String) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }
}

private final class LogBook {

    private let lock = NSLock()
    private var stored: [String] = []

    var messages: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func add(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(message)
    }
}

extension CartService {

    func configDidConclude(setCartOperationName: String?) {
        configDidConclude(setCartOperationName: setCartOperationName, requestMark: markConfigRequest())
    }

    func reset() {
        finishInitialization(beginInitialization(), resetsCart: true)
    }
}

final class CartSpyWebView: WKWebView {

    private(set) var scripts: [String] = []

    override func evaluateJavaScript(_ javaScriptString: String,
                                     completionHandler: (@MainActor @Sendable (Any?, (any Error)?) -> Void)? = nil) {
        scripts.append(javaScriptString)
        completionHandler?(true, nil)
    }

    var sentMessages: [BridgeMessage] {
        scripts.compactMap { script in
            let prefix = "(()=>{try{window.bridgeMessagesHandlers.emit("
            let suffix = ");return!0}catch(_){return!1}})()"
            guard script.hasPrefix(prefix), script.hasSuffix(suffix) else { return nil }
            let quoted = String(script.dropFirst(prefix.count).dropLast(suffix.count))
            guard let data = quoted.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String,
                  let messageData = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(BridgeMessage.self, from: messageData)
        }
    }
}

final class CartPrewarmServiceStub: InAppWebViewPrewarmServiceProtocol {

    let webView = CartSpyWebView()

    func prewarmProcess() {}
    func prewarmResources(for config: ConfigResponse) {}
    func borrowWarmWebView() -> WKWebView? { webView }
    func parkWarmWebView() {}
    func returnWarmWebView(_ webView: WKWebView) {}
    func rememberObservedHosts(_ hosts: [String]) {}
}

@MainActor
func makeCartFacade(params: [String: JSONValue]? = nil) -> (facade: MindboxWebViewFacade, webView: CartSpyWebView) {
    let prewarm = CartPrewarmServiceStub()
    let facade = MindboxWebViewFacade(params: params,
                                      operation: nil,
                                      userAgent: SDKUserAgent.build(),
                                      inAppId: "cart-content",
                                      prewarmService: prewarm,
                                      log: { _ in },
                                      logError: { _ in })
    return (facade, prewarm.webView)
}

@MainActor
func withCartService<T>(_ service: CartServiceProtocol, _ body: () async throws -> T) async rethrows -> T {
    TestConfiguration.configure()
    let base = MBInject.buildTestContainer
    defer {
        MBInject.buildTestContainer = base
        MBInject.mode = .test
    }
    MBInject.buildTestContainer = {
        let container = base()
        container.register(CartServiceProtocol.self) { service }
        return container
    }
    MBInject.mode = .test

    return try await body()
}

final class CartDatabaseStub: DatabaseRepositoryProtocol {

    var limit: Int = 0
    var lifeLimitDate: Date?
    var deprecatedLimit: Int = 0
    var onObjectsDidChange: (() -> Void)?

    private(set) var created: [Event] = []

    func create(event: Event) throws { created.append(event) }
    func readEvent(by transactionId: String) throws -> Event? { nil }
    func update(event: Event) throws {}
    func delete(event: Event) throws {}
    func query(fetchLimit: Int, retryDeadline: TimeInterval) throws -> [Event] { [] }
    func removeDeprecatedEventsIfNeeded() throws {}
    func countDeprecatedEvents() throws -> Int { 0 }
    func erase() throws { created.removeAll() }
    func countEvents() throws -> Int { created.count }
}

final class CartHeldEventRepository: EventRepository {

    private(set) var sentRaw: [Event] = []
    private var pending: ((Result<Data, MindboxError>) -> Void)?

    func answer(_ result: Result<Data, MindboxError>) {
        let completion = pending
        pending = nil
        completion?(result)
    }

    func sendRaw(event: Event, completion: @escaping (Result<Data, MindboxError>) -> Void) {
        sentRaw.append(event)
        pending = completion
    }

    func send(event: Event, completion: @escaping (Result<Void, MindboxError>) -> Void) {
        completion(.success(()))
    }

    func send<T>(type: T.Type, event: Event, completion: @escaping (Result<T, MindboxError>) -> Void) where T: Decodable {}

    func cancelAllRequests() {}
}

@MainActor
func makeCartOperationHandler(cartService: CartServiceProtocol,
                              database: DatabaseRepositoryProtocol = CartDatabaseStub(),
                              events: EventRepository = CartHeldEventRepository()) -> OperationActionHandler {
    OperationActionHandler(featureToggleManager: FeatureToggleManager(),
                           databaseRepository: database,
                           eventRepository: events,
                           inAppEventSender: InappMessageEventSender(inAppMessagesManager: InAppCoreManagerMock()),
                           cartService: cartService,
                           inappInCurrentConfig: { _ in nil })
}

func cartOperationRequest(_ action: BridgeMessage.Action, name: String = "SetCart", productList: JSONValue) -> BridgeMessage {
    .request(action, payload: .object(["operation": .string(name),
                                       "body": .object(["productList": productList])]))
}

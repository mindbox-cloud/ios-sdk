//
//  DynamicParamsFileAcceptanceTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 18.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params file acceptance in the form builder")
struct DynamicParamsFileAcceptanceTests {

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let status: Int
        let body: String
        var testDescription: String { name }
    }

    private static let rejected: [Case] = [
        Case(name: "non-2xx status", status: 500, body: #"{ "html": "x" }"#),
        Case(name: "not found", status: 404, body: #"{ "html": "x" }"#),
        Case(name: "not json", status: 200, body: "<html></html>"),
        Case(name: "json array", status: 200, body: #"[{ "html": "x" }]"#),
        Case(name: "json string", status: 200, body: #""x""#),
        Case(name: "missing value", status: 200, body: #"{ "other": "x" }"#),
        Case(name: "null value", status: 200, body: #"{ "html": null }"#),
        Case(name: "empty string", status: 200, body: #"{ "html": "" }"#),
        Case(name: "one of two paths missing", status: 200, body: #"{ "html": "x" }"#)
    ]

    private let facade: MockInAppConfigurationDataFacade

    init() {
        TestConfiguration.configure()
        guard let mock = DI.injectOrFail(InAppConfigurationDataFacadeProtocol.self) as? MockInAppConfigurationDataFacade else {
            fatalError("Expected MockInAppConfigurationDataFacade from DI")
        }
        facade = mock
    }

    private func makeBuilder(report: ImageFailureReport) -> InappFormBuilder {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AcceptanceStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let preloader = DynamicParamsPreloader(timeout: 5, makeLoader: { ByUrlDynamicParamsLoader(strategy: $0, session: session) })
        return InappFormBuilder(dataFacade: facade, imageFailures: report, dynamicParamsPreloader: preloader)
    }

    private func transition(id: String, url: URL, params: [String: String]) -> InAppTransitionData {
        let layer = WebviewContentBackgroundLayer(baseUrl: "https://inapp.local/popup",
                                                  contentUrl: "https://mindbox.ru/c.html",
                                                  params: [:],
                                                  dynamicParamsLoadingStrategy: .byUrl(.init(url: url, params: params)))
        let content = ModalFormVariant(content: InappFormVariantContent(background: ContentBackground(layers: [.webview(layer)]),
                                                                        elements: nil))
        return InAppTransitionData(inAppId: id, isPriority: false, delayTime: nil, content: .modal(content), frequency: nil, tags: nil)
    }

    private static func uniqueUrl() -> URL {
        URL(string: "https://params.test/\(UUID().uuidString).json")!
    }

    @Test("A well-formed file builds the in-app with the loaded values over the caller's params")
    func acceptedFile() {
        let url = Self.uniqueUrl()
        AcceptanceStubURLProtocol.register(url, .response(status: 200, body: #"{ "html": "<p>x</p>", "data": { "n": 5 } }"#))
        let id = UUID().uuidString

        let formData = makeBuilder(report: .atOnce).makeFormData(transition(id: id, url: url, params: ["html": "html", "n": "data.n"]),
                                                                 extraParams: ["n": .int(1), "keep": .bool(true)],
                                                                 operation: nil)

        #expect(formData?.extraParams == ["html": .string("<p>x</p>"), "n": .int(5), "keep": .bool(true)])
        #expect(facade.dynamicParamsFailures.filter { $0.inappId == id }.isEmpty)
    }

    @Test("A file that does not satisfy the params builds nothing and reports the url", arguments: rejected)
    func rejectedFile(testCase: Case) {
        let url = Self.uniqueUrl()
        AcceptanceStubURLProtocol.register(url, .response(status: testCase.status, body: testCase.body))
        let id = UUID().uuidString
        let params = testCase.name == "one of two paths missing" ? ["html": "html", "title": "title"] : ["html": "html"]

        let formData = makeBuilder(report: .bufferedForThePass).makeFormData(transition(id: id, url: url, params: params),
                                                                             extraParams: nil,
                                                                             operation: nil)

        let reported = facade.dynamicParamsFailures.filter { $0.inappId == id }
        #expect(formData == nil)
        #expect(reported.count == 1)
        #expect(reported.first?.details.hasSuffix(", url: \(url.absoluteString)") == true)
        #expect(reported.first?.report == .bufferedForThePass)
    }

    @Test("A network error builds nothing and reports the url")
    func networkError() {
        let url = Self.uniqueUrl()
        AcceptanceStubURLProtocol.register(url, .error(code: NSURLErrorNotConnectedToInternet))
        let id = UUID().uuidString

        let formData = makeBuilder(report: .atOnce).makeFormData(transition(id: id, url: url, params: ["html": "html"]),
                                                                 extraParams: nil,
                                                                 operation: nil)

        let reported = facade.dynamicParamsFailures.filter { $0.inappId == id }
        #expect(formData == nil)
        #expect(reported.map(\.report) == [.atOnce])
        #expect(reported.first?.details.hasSuffix(", url: \(url.absoluteString)") == true)
    }
}

private final class AcceptanceStubURLProtocol: URLProtocol {

    enum Behavior {
        case response(status: Int, body: String)
        case error(code: Int)
    }

    private static let lock = NSLock()
    private static var behaviors: [String: Behavior] = [:]

    static func register(_ url: URL, _ behavior: Behavior) {
        lock.lock()
        behaviors[url.absoluteString] = behavior
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        let behavior = Self.behaviors[url.absoluteString]
        Self.lock.unlock()

        switch behavior {
        case .response(let status, let body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .error(let code):
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: code))
        case nil:
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL))
        }
    }

    override func stopLoading() {}
}

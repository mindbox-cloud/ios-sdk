//
//  DynamicParamsByUrlDecodingTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 17.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params strategy decoding")
struct DynamicParamsByUrlDecodingTests {

    private static let validParams = #"{ "html": "html", "title": "data.title" }"#

    static func byUrl(url: String? = #""https://example.com/params.json""#, params: String? = validParams) -> String {
        var fields = [#""$type": "ByUrlLoadingStrategy""#]
        if let url { fields.append(#""url": \#(url)"#) }
        if let params { fields.append(#""params": \#(params)"#) }
        return "{ \(fields.joined(separator: ", ")) }"
    }

    private static func layer(strategy: String) -> String {
        #"{ "$type": "webview", "baseUrl": "https://inapp.local/popup", "contentUrl": "https://mindbox.ru/c.html", "params": {}, "dynamicParamsLoadingStrategy": \#(strategy) }"#
    }

    private static func inapp(id: String, strategy: String?) -> String {
        let layer = strategy.map(Self.layer(strategy:))
            ?? #"{ "$type": "webview", "baseUrl": "https://inapp.local/popup", "contentUrl": "https://mindbox.ru/c.html", "params": {} }"#
        return """
        {
          "id": "\(id)", "isPriority": false, "delayTime": null,
          "sdkVersion": { "min": 13, "max": null },
          "frequency": { "$type": "unlimited" },
          "validityPeriod": { "$type": "unlimited" },
          "displayConditions": null,
          "targeting": { "nodes": [{ "$type": "true" }], "$type": "and" },
          "form": { "variants": [{ "$type": "modal", "imageUrl": "", "redirectUrl": "", "intentPayload": "",
            "content": { "background": { "layers": [\(layer)] }, "elements": null } }] },
          "tags": null
        }
        """
    }

    private func decodeStrategy(_ json: String) throws -> DynamicParamsLoadingStrategy {
        try JSONDecoder().decode(DynamicParamsLoadingStrategy.self, from: Data(json.utf8))
    }

    private func decodeLayer(_ strategy: String) throws -> WebviewContentBackgroundLayerDTO {
        let layer = try JSONDecoder().decode(ContentBackgroundLayerDTO.self, from: Data(Self.layer(strategy: strategy).utf8))
        guard case .webview(let webview) = layer else { throw LayerError.notWebview }
        return webview
    }

    private enum LayerError: Error {
        case notWebview
    }

    private func decodeConfig(_ inapps: [String]) throws -> ConfigResponse {
        TestConfiguration.configure()
        let json = #"{ "inapps": [\#(inapps.joined(separator: ","))] }"#
        return try JSONDecoder().decode(ConfigResponse.self, from: Data(json.utf8))
    }

    @Test("A valid by-url strategy gives the url and the params and no ticket")
    func validByUrl() throws {
        let strategy = try decodeStrategy(Self.byUrl())

        let byUrl = try #require(strategy.byUrl)
        #expect(byUrl.url == URL(string: "https://example.com/params.json"))
        #expect(byUrl.params == ["html": "html", "title": "data.title"])
        #expect(strategy.ticket == nil)
    }

    @Test("A plain http url is accepted")
    func httpUrl() throws {
        let strategy = try decodeStrategy(Self.byUrl(url: #""http://example.com/params.json""#))
        #expect(strategy.byUrl?.url.scheme == "http")
    }

    @Test("A url with a query string is kept whole")
    func urlWithQuery() throws {
        let strategy = try decodeStrategy(Self.byUrl(url: #""https://example.com/p.json?a=1&b=2""#))
        #expect(strategy.byUrl?.url.absoluteString == "https://example.com/p.json?a=1&b=2")
    }

    @Test("A by-url strategy in a webview layer is reachable from the layer")
    func byUrlInLayer() throws {
        let webview = try decodeLayer(Self.byUrl())
        #expect(webview.dynamicParamsLoadingStrategy?.byUrl?.params == ["html": "html", "title": "data.title"])
    }

    @Test("An invalid url fails to decode",
          arguments: [
            "null", "5", "true", #""""#, #""   ""#, #""not a url""#, #""/relative/path.json""#,
            #""example.com/params.json""#, #""ftp://example.com/params.json""#, #""file:///tmp/params.json""#,
            #""mailto:a@example.com""#, #""https://host/file name.json""#, #""https://""#, #""https:///params.json""#, "[]", "{}"
          ])
    func invalidUrl(url: String) {
        #expect(throws: (any Error).self) {
            try decodeStrategy(Self.byUrl(url: url))
        }
    }

    @Test("A missing url fails to decode")
    func missingUrl() {
        #expect(throws: (any Error).self) {
            try decodeStrategy(Self.byUrl(url: nil))
        }
    }

    @Test("Invalid params fail to decode",
          arguments: [
            "null", "{}", "[]", #""html""#, "5",
            #"{ "": "html" }"#, #"{ "html": "" }"#,
            #"{ "html": 1 }"#, #"{ "html": null }"#, #"{ "html": true }"#, #"{ "html": ["a"] }"#, #"{ "html": { "a": "b" } }"#,
            #"{ "ok": "ok", "bad": "" }"#, #"{ "ok": "ok", "": "path" }"#, #"{ "ok": "ok", "bad": 2 }"#
          ])
    func invalidParams(params: String) {
        #expect(throws: (any Error).self) {
            try decodeStrategy(Self.byUrl(params: params))
        }
    }

    @Test("Missing params fail to decode")
    func missingParams() {
        #expect(throws: (any Error).self) {
            try decodeStrategy(Self.byUrl(params: nil))
        }
    }

    @Test("An unknown type fails to decode",
          arguments: [#"{ "$type": "ByMagicLoadingStrategy" }"#,
                      #"{ "$type": "" }"#,
                      #"{ "$type": "byurlloadingstrategy", "url": "https://example.com/a.json", "params": { "a": "b" } }"#,
                      #"{ "url": "https://example.com/a.json", "params": { "a": "b" } }"#])
    func unknownType(json: String) {
        #expect(throws: (any Error).self) {
            try decodeStrategy(json)
        }
    }

    @Test("By-operation parsing is unchanged and carries a ticket")
    func byOperationUnchanged() throws {
        let json = #"{ "$type": "ByOperationLoadingStrategy", "operation": "Template.Personalize", "ticket": { "required": true, "timeout": "00:00:02" } }"#

        let strategy = try decodeStrategy(json)

        #expect(strategy.ticket == .init(required: true, timeout: 2.0))
        #expect(strategy.byUrl == nil)
    }

    @Test("By-operation still fails without a ticket")
    func byOperationWithoutTicket() {
        let json = #"{ "$type": "ByOperationLoadingStrategy", "operation": "Template.Personalize" }"#
        #expect(throws: (any Error).self) {
            try decodeStrategy(json)
        }
    }

    @Test("An in-app with an invalid by-url strategy is dropped and the others stay")
    func invalidByUrlDropsTheInapp() throws {
        let response = try decodeConfig([
            Self.inapp(id: "A", strategy: Self.byUrl(url: #""ftp://example.com/a.json""#)),
            Self.inapp(id: "B", strategy: nil),
            Self.inapp(id: "C", strategy: Self.byUrl(params: "{}")),
            Self.inapp(id: "D", strategy: Self.byUrl())
        ])

        #expect(response.inapps?.elements.map(\.id) == ["B", "D"])
    }

    @Test("An in-app with an unknown strategy type is dropped and the others stay")
    func unknownTypeDropsTheInapp() throws {
        let response = try decodeConfig([
            Self.inapp(id: "A", strategy: #"{ "$type": "ByMagicLoadingStrategy" }"#),
            Self.inapp(id: "B", strategy: Self.byUrl())
        ])

        #expect(response.inapps?.elements.map(\.id) == ["B"])
    }

    @Test("A valid by-url in-app carries its strategy into the candidate")
    func validByUrlReachesTheCandidate() throws {
        let response = try decodeConfig([Self.inapp(id: "A", strategy: Self.byUrl())])

        let candidates = DI.injectOrFail(InappFilterProtocol.self).candidates(from: response)

        let variant = try #require(candidates.renderable.first?.form.variants.first(where: { $0.isOverlayPresentable }))
        #expect(variant.dynamicParamsLoadingStrategy?.byUrl?.url.absoluteString == "https://example.com/params.json")
        #expect(variant.dynamicParamsLoadingStrategy?.ticket == nil)
    }
}

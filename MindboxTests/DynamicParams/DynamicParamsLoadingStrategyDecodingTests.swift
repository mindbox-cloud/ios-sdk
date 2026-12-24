//
//  DynamicParamsLoadingStrategyDecodingTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Dynamic params strategy decoding")
struct DynamicParamsLoadingStrategyDecodingTests {

    private enum Reason {
        static let notAnObject = "dynamicParamsLoadingStrategy is not an object"
        static let unknownType = "dynamicParamsLoadingStrategy has unknown $type"
        static let ticket = "dynamicParamsLoadingStrategy.ticket is missing or is not an object"
        static let required = "dynamicParamsLoadingStrategy.ticket.required is missing or is not a boolean"
        static let timeout = "dynamicParamsLoadingStrategy.ticket.timeout is missing or is not a positive TimeSpan"
    }

    private static func strategy(type: String = #""$type": "ByOperationLoadingStrategy","#,
                                 ticket: String = #""ticket": { "required": true, "timeout": "00:00:02" }"#) -> String {
        "{ \(type) \"operation\": \"Template.Personalize\", \(ticket) }"
    }

    private static func layer(strategy: String?) -> String {
        let field = strategy.map { #", "dynamicParamsLoadingStrategy": \#($0)"# } ?? ""
        return #"{ "$type": "webview", "baseUrl": "https://inapp.local/popup", "contentUrl": "https://mindbox.ru/c.html", "params": {}\#(field) }"#
    }

    private func decodeLayer(_ json: String) throws -> WebviewContentBackgroundLayerDTO {
        let layer = try JSONDecoder().decode(ContentBackgroundLayerDTO.self, from: Data(json.utf8))
        guard case .webview(let webview) = layer else {
            throw DecodingFailure.notWebview
        }
        return webview
    }

    private enum DecodingFailure: Error {
        case notWebview
    }

    private static func inapp(id: String, strategy: String?) -> String {
        """
        {
          "id": "\(id)", "isPriority": false, "delayTime": null,
          "sdkVersion": { "min": 13, "max": null },
          "frequency": { "$type": "unlimited" },
          "validityPeriod": { "$type": "unlimited" },
          "displayConditions": null,
          "targeting": { "nodes": [{ "$type": "true" }], "$type": "and" },
          "form": { "variants": [{ "$type": "modal", "imageUrl": "", "redirectUrl": "", "intentPayload": "",
            "content": { "background": { "layers": [\(layer(strategy: strategy))] }, "elements": null } }] },
          "tags": null
        }
        """
    }

    private func decodeConfig(_ inapps: [String]) throws -> ConfigResponse {
        TestConfiguration.configure()
        let json = #"{ "inapps": [\#(inapps.joined(separator: ","))] }"#
        return try JSONDecoder().decode(ConfigResponse.self, from: Data(json.utf8))
    }

    @Test("A valid strategy gives the ticket flag and the timeout in seconds")
    func validStrategy() throws {
        let webview = try decodeLayer(Self.layer(strategy: Self.strategy()))

        let ticket = try #require(webview.dynamicParamsLoadingStrategy?.ticket)
        #expect(ticket.required == true)
        #expect(ticket.timeout == 2.0)
    }

    @Test("required false and a fractional timeout are read as they are")
    func fractionalTimeout() throws {
        let strategy = Self.strategy(ticket: #""ticket": { "required": false, "timeout": "00:00:00.5" }"#)
        let webview = try decodeLayer(Self.layer(strategy: strategy))

        let ticket = try #require(webview.dynamicParamsLoadingStrategy?.ticket)
        #expect(ticket.required == false)
        #expect(ticket.timeout == 0.5)
    }

    @Test("Without the key the layer has no strategy")
    func absentKey() throws {
        let webview = try decodeLayer(Self.layer(strategy: nil))
        #expect(webview.dynamicParamsLoadingStrategy == nil)
    }

    @Test("A null strategy is no strategy")
    func nullStrategy() throws {
        let webview = try decodeLayer(Self.layer(strategy: "null"))
        #expect(webview.dynamicParamsLoadingStrategy == nil)
    }

    @Test("A malformed strategy throws its own error with the reason",
          arguments: [
            (#""abc""#, Reason.notAnObject),
            ("5", Reason.notAnObject),
            ("[]", Reason.notAnObject),
            (strategy(type: ""), Reason.unknownType),
            (strategy(type: #""$type": "","#), Reason.unknownType),
            (strategy(type: #""$type": "Other","#), Reason.unknownType),
            (strategy(type: #""$type": 5,"#), Reason.unknownType),
            (strategy(ticket: #""x": 1"#), Reason.ticket),
            (strategy(ticket: #""ticket": "x""#), Reason.ticket),
            (strategy(ticket: #""ticket": null"#), Reason.ticket),
            (strategy(ticket: #""ticket": { "timeout": "00:00:02" }"#), Reason.required),
            (strategy(ticket: #""ticket": { "required": "true", "timeout": "00:00:02" }"#), Reason.required),
            (strategy(ticket: #""ticket": { "required": 1, "timeout": "00:00:02" }"#), Reason.required),
            (strategy(ticket: #""ticket": { "required": null, "timeout": "00:00:02" }"#), Reason.required),
            (strategy(ticket: #""ticket": { "required": true }"#), Reason.timeout),
            (strategy(ticket: #""ticket": { "required": true, "timeout": 2 }"#), Reason.timeout),
            (strategy(ticket: #""ticket": { "required": true, "timeout": "abc" }"#), Reason.timeout),
            (strategy(ticket: #""ticket": { "required": true, "timeout": "00:00:00" }"#), Reason.timeout),
            (strategy(ticket: #""ticket": { "required": true, "timeout": "-00:00:02" }"#), Reason.timeout),
            (strategy(ticket: #""ticket": { "required": true, "timeout": null }"#), Reason.timeout)
          ])
    func malformedStrategy(strategy: String, reason: String) {
        #expect(throws: DynamicParamsLoadingStrategyError(reason: reason)) {
            try decodeLayer(Self.layer(strategy: strategy))
        }
    }

    @Test("Unknown fields in the strategy and in the ticket are ignored")
    func unknownFieldsAreIgnored() throws {
        let strategy = Self.strategy(
            ticket: #""ticket": { "required": true, "timeout": "00:00:02", "extra": [1, 2] }, "future": { "a": 1 }"#
        )
        let webview = try decodeLayer(Self.layer(strategy: strategy))

        #expect(webview.dynamicParamsLoadingStrategy?.ticket == .init(required: true, timeout: 2.0))
    }

    @Test("An in-app with a malformed strategy is dropped, the next one stays")
    func malformedStrategyDropsTheInapp() throws {
        let response = try decodeConfig([
            Self.inapp(id: "A", strategy: Self.strategy(type: #""$type": "Other","#)),
            Self.inapp(id: "B", strategy: nil)
        ])

        #expect(response.inapps?.elements.map(\.id) == ["B"])
    }

    @Test("An in-app with a valid strategy survives and carries it into the candidate")
    func validStrategySurvivesToTheCandidate() throws {
        let response = try decodeConfig([Self.inapp(id: "A", strategy: Self.strategy())])
        #expect(response.inapps?.elements.map(\.id) == ["A"])

        let candidates = DI.injectOrFail(InappFilterProtocol.self).candidates(from: response)

        let variant = try #require(candidates.renderable.first?.form.variants.first(where: { $0.isOverlayPresentable }))
        #expect(variant.dynamicParamsLoadingStrategy?.ticket?.required == true)
    }

    @Test("A variant reports the strategy of its webview layer only")
    func variantStrategy() throws {
        let imageLayer = ImageContentBackgroundLayer(action: .unknown, source: .unknown)
        let plain = WebviewContentBackgroundLayer(baseUrl: "b", contentUrl: "c", params: [:])
        let withStrategy = WebviewContentBackgroundLayer(
            baseUrl: "b", contentUrl: "c", params: [:],
            dynamicParamsLoadingStrategy: try JSONDecoder().decode(DynamicParamsLoadingStrategy.self,
                                                                  from: Data(Self.strategy().utf8))
        )

        func variant(_ layers: [ContentBackgroundLayer]) -> MindboxFormVariant {
            .modal(ModalFormVariant(content: InappFormVariantContent(background: ContentBackground(layers: layers),
                                                                    elements: nil)))
        }

        #expect(variant([.image(imageLayer)]).dynamicParamsLoadingStrategy == nil)
        #expect(variant([.webview(plain)]).dynamicParamsLoadingStrategy == nil)
        #expect(variant([.webview(plain), .webview(withStrategy)]).dynamicParamsLoadingStrategy != nil)
    }
}

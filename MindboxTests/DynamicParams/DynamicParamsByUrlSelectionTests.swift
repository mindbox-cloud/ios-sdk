//
//  DynamicParamsByUrlSelectionTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 17.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params in selection")
struct DynamicParamsByUrlSelectionTests {

    private enum Id {
        static let byUrl = "11111111-1111-1111-1111-111111111111"
        static let byOperation = "22222222-2222-2222-2222-222222222222"
        static let asker = "33333333-3333-3333-3333-333333333333"
        static let place = "by-url-place"
    }

    private let mapper: InappMapper
    private let builder: RequestedInappBuilder
    private let filter: InappFilterProtocol

    init() {
        TestConfiguration.configure()
        SessionTemporaryStorage.shared.erase()
        DI.injectOrFail(PersistenceStorage.self).shownDatesByInApp = [:]

        filter = DI.injectOrFail(InappFilterProtocol.self)
        let facade = DI.injectOrFail(InAppConfigurationDataFacadeProtocol.self)
        mapper = InappMapper(targetingChecker: DI.injectOrFail(InAppTargetingCheckerProtocol.self),
                             inappFilterService: filter,
                             dataFacade: facade)
        builder = RequestedInappBuilder(inappFilterService: filter, dataFacade: facade)
    }

    private static let byUrlStrategy = DynamicParamsByUrlDecodingTests.byUrl()

    private static let byOperationStrategy = """
    { "$type": "ByOperationLoadingStrategy", "operation": "Template.Personalize",
      "ticket": { "required": true, "timeout": "00:00:02" } }
    """

    private static func inapp(id: String, strategy: String, embeddedAt place: String? = nil) -> String {
        let variant = place.map { #""$type": "embedded", "placeSystemName": "\#($0)""# }
            ?? #""$type": "modal", "imageUrl": "", "redirectUrl": "", "intentPayload": """#
        return """
        {
          "id": "\(id)", "isPriority": false, "delayTime": null,
          "sdkVersion": { "min": 13, "max": null },
          "frequency": { "$type": "unlimited" },
          "validityPeriod": { "$type": "unlimited" },
          "displayConditions": null,
          "targeting": { "nodes": [{ "$type": "true" }], "$type": "and" },
          "form": { "variants": [{ \(variant),
            "content": { "background": { "layers": [{ "$type": "webview", "baseUrl": "https://inapp.local/popup",
              "contentUrl": "https://mindbox.ru/c.html", "params": {},
              "dynamicParamsLoadingStrategy": \(strategy) }] }, "elements": null } }] },
          "tags": null
        }
        """
    }

    private func candidates(_ inapps: [String]) throws -> ConfigCandidates {
        let json = #"{ "inapps": [\#(inapps.joined(separator: ","))] }"#
        let response = try JSONDecoder().decode(ConfigResponse.self, from: Data(json.utf8))
        return filter.candidates(from: response)
    }

    private func build(_ id: String, _ config: ConfigCandidates) async -> InAppFormData? {
        await withCheckedContinuation { continuation in
            builder.build(id, params: [:], from: config) { continuation.resume(returning: $0) }
        }
    }

    @Test("Show by id still refuses an in-app with a by-operation strategy")
    func showByIdRefusesByOperation() async throws {
        let config = try candidates([Self.inapp(id: Id.byOperation, strategy: Self.byOperationStrategy)])

        #expect(await build(Id.byOperation, config) == nil)
    }

    @Test("The showable answer keeps a by-url in-app and drops a by-operation one")
    func showableAnswer() async throws {
        let config = try candidates([Self.inapp(id: Id.byUrl, strategy: Self.byUrlStrategy),
                                     Self.inapp(id: Id.byOperation, strategy: Self.byOperationStrategy)])

        let ids = await withCheckedContinuation { continuation in
            mapper.getShowableInappIds([Id.byUrl, Id.byOperation], askedBy: Id.asker, config) {
                continuation.resume(returning: $0)
            }
        }

        #expect(ids == [Id.byUrl])
    }

    @Test("A place skips an embedded block with a by-url strategy")
    func embeddedBlockSkipsByUrl() async throws {
        let config = try candidates([Self.inapp(id: Id.byUrl, strategy: Self.byUrlStrategy, embeddedAt: Id.place)])

        let result: EmbeddedPlaceSelection = await withCheckedContinuation { continuation in
            mapper.selectInappForPlace(Id.place, trigger: nil, config) { continuation.resume(returning: $0) }
        }

        #expect(result == .decided(nil))
    }
}

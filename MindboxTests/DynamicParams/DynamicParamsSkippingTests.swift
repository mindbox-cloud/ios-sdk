//
//  DynamicParamsSkippingTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Dynamic params in selection")
struct DynamicParamsSkippingTests {

    private enum Id {
        static let strategy = "11111111-1111-1111-1111-111111111111"
        static let ordinary = "22222222-2222-2222-2222-222222222222"
        static let secondOrdinary = "33333333-3333-3333-3333-333333333333"
        static let place = "dynamic-params-place"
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

    private static func strategy(required: Bool, timeout: String = "00:00:02") -> String {
        """
        { "$type": "ByOperationLoadingStrategy", "operation": "Template.Personalize",
          "ticket": { "required": \(required), "timeout": "\(timeout)" } }
        """
    }

    private static func inapp(id: String, strategy: String? = nil, embeddedAt place: String? = nil) -> String {
        let field = strategy.map { #", "dynamicParamsLoadingStrategy": \#($0)"# } ?? ""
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
              "contentUrl": "https://mindbox.ru/c.html", "params": {}\(field) }] }, "elements": null } }] },
          "tags": null
        }
        """
    }

    private func candidates(_ inapps: [String]) throws -> ConfigCandidates {
        let json = #"{ "inapps": [\#(inapps.joined(separator: ","))] }"#
        let response = try JSONDecoder().decode(ConfigResponse.self, from: Data(json.utf8))
        return filter.candidates(from: response)
    }

    private func trigger(_ candidates: ConfigCandidates) async -> InAppFormData? {
        await withCheckedContinuation { continuation in
            mapper.handleInapps(nil, candidates) { continuation.resume(returning: $0) }
        }
    }

    private func selection(_ candidates: ConfigCandidates) async -> EmbeddedPlaceSelection {
        await withCheckedContinuation { continuation in
            mapper.selectInappForPlace(Id.place, trigger: nil, candidates) { continuation.resume(returning: $0) }
        }
    }

    @Test("A strategy in-app wins the trigger like any other")
    func strategyInappWinsTheTrigger() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true)),
                                     Self.inapp(id: Id.ordinary)])

        let formData = await trigger(config)

        #expect(formData?.inAppId == Id.strategy)
        #expect(formData?.content.dynamicParamsLoadingStrategy != nil)
    }

    @Test("An ordinary in-app ahead of a strategy one still wins")
    func ordinaryInappAheadStillWins() async throws {
        let config = try candidates([Self.inapp(id: Id.ordinary),
                                     Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true))])

        let formData = await trigger(config)

        #expect(formData?.inAppId == Id.ordinary)
        #expect(formData?.content.dynamicParamsLoadingStrategy == nil)
    }

    @Test("Only a strategy in-app gives its form")
    func triggerWithOnlyAStrategyInapp() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true))])

        let formData = await trigger(config)

        #expect(formData != nil)
        #expect(formData?.inAppId == Id.strategy)
    }

    @Test("A place skips the strategy block and takes the ordinary one without a ticket")
    func placeSkipsTheStrategyBlock() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true), embeddedAt: Id.place),
                                     Self.inapp(id: Id.ordinary, embeddedAt: Id.place)])

        let result = await selection(config)

        #expect(result.inapp?.inAppId == Id.ordinary)
    }

    @Test("A place with only a strategy block is empty")
    func placeWithOnlyAStrategyBlock() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true), embeddedAt: Id.place)])

        #expect(await selection(config) == .decided(nil))
    }

    @Test("A page is not offered a strategy in-app")
    func pageDropsTheStrategyInapp() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true)),
                                     Self.inapp(id: Id.ordinary)])

        let ids = await withCheckedContinuation { continuation in
            mapper.getShowableInappIds([Id.strategy, Id.ordinary], askedBy: Id.secondOrdinary, config) {
                continuation.resume(returning: $0)
            }
        }

        #expect(ids == [Id.ordinary])
    }

    @Test("Show by id refuses a strategy in-app and builds an ordinary one")
    func showByIdRefusesAStrategyInapp() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true)),
                                     Self.inapp(id: Id.ordinary)])

        let refused = await withCheckedContinuation { continuation in
            builder.build(Id.strategy, params: [:], from: config) { continuation.resume(returning: try? $0.get()) }
        }
        let built = await withCheckedContinuation { continuation in
            builder.build(Id.ordinary, params: [:], from: config) { continuation.resume(returning: try? $0.get()) }
        }

        #expect(refused == nil)
        #expect(built != nil)
    }
}

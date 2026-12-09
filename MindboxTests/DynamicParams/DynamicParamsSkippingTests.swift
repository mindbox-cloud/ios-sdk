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

@Suite("Dynamic params skipping")
struct DynamicParamsSkippingTests {

    private enum Id {
        static let strategy = "11111111-1111-1111-1111-111111111111"
        static let ordinary = "22222222-2222-2222-2222-222222222222"
        static let secondOrdinary = "33333333-3333-3333-3333-333333333333"
        static let place = "dynamic-params-place"
    }

    private let spy = TicketServiceSpy()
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
                             dataFacade: facade,
                             ticketService: spy)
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

    @Test("A skipped strategy in-app asks for a ticket, the ordinary one is shown")
    func triggerSkipsAndRequestsTicket() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true)),
                                     Self.inapp(id: Id.ordinary)])

        let formData = await trigger(config)

        #expect(formData?.inAppId == Id.ordinary)
        #expect(spy.timeouts == [2.0])
    }

    @Test("Only a strategy in-app gives no form and one ticket request")
    func triggerWithOnlyAStrategyInapp() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true))])

        #expect(await trigger(config) == nil)
        #expect(spy.timeouts == [2.0])
    }

    @Test("A strategy without a required ticket is skipped silently")
    func triggerWithTicketNotRequired() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: false)),
                                     Self.inapp(id: Id.ordinary)])

        #expect(await trigger(config)?.inAppId == Id.ordinary)
        #expect(spy.timeouts.isEmpty)
    }

    @Test("A strategy in-app behind the winner is not looked at")
    func triggerDoesNotLookPastTheWinner() async throws {
        let config = try candidates([Self.inapp(id: Id.ordinary),
                                     Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true))])

        #expect(await trigger(config)?.inAppId == Id.ordinary)
        #expect(spy.timeouts.isEmpty)
    }

    @Test("Ordinary in-apps request no ticket")
    func triggerWithOrdinaryInappsOnly() async throws {
        let config = try candidates([Self.inapp(id: Id.ordinary), Self.inapp(id: Id.secondOrdinary)])

        #expect(await trigger(config) != nil)
        #expect(spy.timeouts.isEmpty)
    }

    @Test("Every trigger pass asks for a ticket again")
    func everyPassAsksAgain() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true))])

        _ = await trigger(config)
        _ = await trigger(config)

        #expect(spy.timeouts == [2.0, 2.0])
    }

    @Test("A place skips the strategy block and takes the ordinary one without a ticket")
    func placeSkipsTheStrategyBlock() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true), embeddedAt: Id.place),
                                     Self.inapp(id: Id.ordinary, embeddedAt: Id.place)])

        let result = await selection(config)

        #expect(result.inapp?.inAppId == Id.ordinary)
        #expect(spy.timeouts.isEmpty)
    }

    @Test("A place with only a strategy block is empty")
    func placeWithOnlyAStrategyBlock() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true), embeddedAt: Id.place)])

        #expect(await selection(config) == .decided(nil))
        #expect(spy.timeouts.isEmpty)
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
        #expect(spy.timeouts.isEmpty)
    }

    @Test("Show by id refuses a strategy in-app and builds an ordinary one")
    func showByIdRefusesAStrategyInapp() async throws {
        let config = try candidates([Self.inapp(id: Id.strategy, strategy: Self.strategy(required: true)),
                                     Self.inapp(id: Id.ordinary)])

        let refused = await withCheckedContinuation { continuation in
            builder.build(Id.strategy, params: [:], from: config) { continuation.resume(returning: $0) }
        }
        let built = await withCheckedContinuation { continuation in
            builder.build(Id.ordinary, params: [:], from: config) { continuation.resume(returning: $0) }
        }

        #expect(refused == nil)
        #expect(built != nil)
        #expect(spy.timeouts.isEmpty)
    }
}

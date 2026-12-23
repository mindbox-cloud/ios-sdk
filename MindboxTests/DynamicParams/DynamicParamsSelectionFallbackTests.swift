//
//  DynamicParamsSelectionFallbackTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 18.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params failure in selection")
struct DynamicParamsSelectionFallbackTests {

    private static let unreachable = #"{ "$type": "ByUrlLoadingStrategy", "url": "http://127.0.0.1:9/params.json", "params": { "html": "html" } }"#

    private let mapper: InappMapper
    private let builder: RequestedInappBuilder
    private let filter: InappFilterProtocol
    private let facade: MockInAppConfigurationDataFacade

    init() {
        TestConfiguration.configure()
        SessionTemporaryStorage.shared.erase()
        DI.injectOrFail(PersistenceStorage.self).shownDatesByInApp = [:]

        filter = DI.injectOrFail(InappFilterProtocol.self)
        guard let mock = DI.injectOrFail(InAppConfigurationDataFacadeProtocol.self) as? MockInAppConfigurationDataFacade else {
            fatalError("Expected MockInAppConfigurationDataFacade from DI")
        }
        facade = mock
        mapper = InappMapper(targetingChecker: DI.injectOrFail(InAppTargetingCheckerProtocol.self),
                             inappFilterService: filter,
                             dataFacade: mock)
        builder = RequestedInappBuilder(inappFilterService: filter, dataFacade: mock)
    }

    private static func inapp(id: String, strategy: String?) -> String {
        let field = strategy.map { #", "dynamicParamsLoadingStrategy": \#($0)"# } ?? ""
        return """
        {
          "id": "\(id)", "isPriority": false, "delayTime": null,
          "sdkVersion": { "min": 13, "max": null },
          "frequency": { "$type": "unlimited" },
          "validityPeriod": { "$type": "unlimited" },
          "displayConditions": null,
          "targeting": { "nodes": [{ "$type": "true" }], "$type": "and" },
          "form": { "variants": [{ "$type": "modal", "imageUrl": "", "redirectUrl": "", "intentPayload": "",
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

    private func failures(of id: String) -> [DynamicParamsFailureRecord] {
        facade.dynamicParamsFailures.filter { $0.inappId == id }
    }

    private func resolve(_ id: String, _ candidates: ConfigCandidates) async -> Result<InAppFormData, RequestedInappFailure> {
        await withCheckedContinuation { continuation in
            builder.build(id, params: ["a": .int(1)], from: candidates) { continuation.resume(returning: $0) }
        }
    }

    @Test("The trigger moves on to the next suitable in-app when the file of the first fails")
    func triggerFallsThrough() async throws {
        let failing = UUID().uuidString
        let next = UUID().uuidString
        let config = try candidates([Self.inapp(id: failing, strategy: Self.unreachable),
                                     Self.inapp(id: next, strategy: nil)])

        let formData = await trigger(config)

        #expect(formData?.inAppId == next)
        #expect(failures(of: failing).count == 1)
        #expect(failures(of: failing).first?.report == .bufferedForThePass)
        #expect(failures(of: failing).first?.details.hasSuffix(", url: http://127.0.0.1:9/params.json") == true)
        #expect(failures(of: next).isEmpty)
    }

    @Test("The trigger shows nothing when the only in-app has a failing file")
    func triggerWithOnlyAFailingInapp() async throws {
        let failing = UUID().uuidString
        let config = try candidates([Self.inapp(id: failing, strategy: Self.unreachable)])

        #expect(await trigger(config) == nil)
        #expect(failures(of: failing).count == 1)
    }

    @Test("Show by id of an id the config does not have answers not found")
    func showByIdOfAnUnknownId() async throws {
        let config = try candidates([Self.inapp(id: UUID().uuidString, strategy: nil)])

        #expect(await resolve(UUID().uuidString, config).failure == .notFound)
    }

    @Test("Show by id builds nothing for a failing file and reports it at once")
    func showByIdReportsAtOnce() async throws {
        let failing = UUID().uuidString
        let config = try candidates([Self.inapp(id: failing, strategy: Self.unreachable)])

        let result = await resolve(failing, config)

        #expect(result.failure == .dynamicParamsNotLoaded)
        #expect(failures(of: failing).map(\.report) == [.atOnce])
    }

    @Test("Show by id of an in-app without a strategy keeps the caller's params and reports nothing")
    func showByIdWithoutStrategy() async throws {
        let plain = UUID().uuidString
        let config = try candidates([Self.inapp(id: plain, strategy: nil)])

        let formData = await withCheckedContinuation { continuation in
            builder.build(plain, params: ["a": .int(1)], from: config) { continuation.resume(returning: try? $0.get()) }
        }

        #expect(formData?.extraParams == ["a": .int(1)])
        #expect(failures(of: plain).isEmpty)
    }
}

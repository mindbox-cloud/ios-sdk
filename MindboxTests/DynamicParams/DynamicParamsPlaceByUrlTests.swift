//
//  DynamicParamsPlaceByUrlTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 21.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params at an embedded block place")
struct DynamicParamsPlaceByUrlTests {

    private enum Id {
        static let first = "11111111-1111-1111-1111-111111111111"
        static let second = "22222222-2222-2222-2222-222222222222"
        static let third = "33333333-3333-3333-3333-333333333333"
        static let place = "by-url-place"
    }

    private static let urlFirst = "https://example.com/first.json"
    private static let urlSecond = "https://example.com/second.json"
    private static let urlThird = "https://example.com/third.json"

    private static func byUrl(_ url: String) -> String {
        DynamicParamsByUrlDecodingTests.byUrl(url: #""\#(url)""#)
    }

    private static let unmetSegment = """
    { "nodes": [{ "kind": "positive", "segmentationInternalId": "42",
                  "segmentationExternalId": "79ff415d-5bcf-45c8-ba78-bbf559083b5b",
                  "segmentExternalId": "79ff415d-5bcf-45c8-ba78-bbf559083b5b", "$type": "segment" }], "$type": "and" }
    """

    private static let byOperation = """
    { "$type": "ByOperationLoadingStrategy", "operation": "Template.Personalize",
      "ticket": { "required": true, "timeout": "00:00:02" } }
    """

    private static func inapp(id: String,
                              strategy: String?,
                              layerParams: String = "{}",
                              tags: String = "null",
                              place: String? = Id.place,
                              targeting: String = #"{ "nodes": [{ "$type": "true" }], "$type": "and" }"#) -> String {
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
          "targeting": \(targeting),
          "form": { "variants": [{ \(variant),
            "content": { "background": { "layers": [{ "$type": "webview", "baseUrl": "https://inapp.local/popup",
              "contentUrl": "https://mindbox.ru/c.html", "params": \(layerParams)\(field) }] }, "elements": null } }] },
          "tags": \(tags)
        }
        """
    }

    private final class LoaderStub: DynamicParamsLoader {
        let outcome: DynamicParamsLoadResult?
        init(_ outcome: DynamicParamsLoadResult?) { self.outcome = outcome }
        func load(completion: @escaping (DynamicParamsLoadResult) -> Void) {
            if let outcome { completion(outcome) }
        }
        func cancel() {}
    }

    private final class Downloads {
        private let lock = NSLock()
        private var requested: [String] = []
        var urls: [String] {
            lock.lock()
            defer { lock.unlock() }
            return requested
        }
        let outcomes: [String: DynamicParamsLoadResult]

        init(_ outcomes: [String: DynamicParamsLoadResult]) { self.outcomes = outcomes }

        func makeLoader(_ strategy: DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoader {
            lock.lock()
            requested.append(strategy.url.absoluteString)
            lock.unlock()
            return LoaderStub(outcomes[strategy.url.absoluteString])
        }
    }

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
    }

    private func select(_ inapps: [String],
                        downloads: Downloads,
                        timeout: TimeInterval = 3,
                        dataFacade: InAppConfigurationDataFacadeProtocol? = nil) async throws -> EmbeddedPlaceSelection {
        let json = #"{ "inapps": [\#(inapps.joined(separator: ","))] }"#
        let response = try JSONDecoder().decode(ConfigResponse.self, from: Data(json.utf8))
        let candidates = filter.candidates(from: response)
        let mapper = InappMapper(targetingChecker: DI.injectOrFail(InAppTargetingCheckerProtocol.self),
                                 inappFilterService: filter,
                                 dataFacade: dataFacade ?? facade,
                                 dynamicParamsPreloader: DynamicParamsPreloader(timeout: timeout, makeLoader: downloads.makeLoader))
        return await withCheckedContinuation { continuation in
            mapper.selectInappForPlace(Id.place, trigger: nil, candidates) { continuation.resume(returning: $0) }
        }
    }

    private func failure(_ details: String = "boom") -> DynamicParamsLoadResult {
        .failure(DynamicParamsLoadFailure(kind: .network, details: details))
    }

    private struct SentFailures: Decodable {
        struct Failure: Decodable, Equatable {
            let inappId: String
            let failureReason: String
            let errorDetails: String?
            let tags: [String: String]?
        }

        let errors: [Failure]
    }

    private func realFacade(_ repository: InappShowFailureDatabaseRepositoryMock) -> InAppConfigurationDataFacade {
        InAppConfigurationDataFacade(segmentationService: MockSegmentationService(),
                                     targetingChecker: DI.injectOrFail(InAppTargetingCheckerProtocol.self),
                                     imageService: DI.injectOrFail(ImageDownloadServiceProtocol.self),
                                     tracker: DI.injectOrFail(InAppMessagesTracker.self),
                                     failureManager: InappShowFailureManager(databaseRepository: repository,
                                                                             featureToggleManager: FeatureToggleManager()))
    }

    private func sentBatches(_ repository: InappShowFailureDatabaseRepositoryMock,
                             reaching expected: Int) async throws -> [[SentFailures.Failure]] {
        for _ in 0..<100 where repository.createdEvents.count < expected {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        return try repository.createdEvents.map { try JSONDecoder().decode(SentFailures.self, from: Data($0.body.utf8)).errors }
    }

    private var twoByUrlCandidates: [String] {
        [Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst), tags: #"{ "t": "one" }"#),
         Self.inapp(id: Id.second, strategy: Self.byUrl(Self.urlSecond), tags: #"{ "t": "two" }"#)]
    }

    @Test("With no winner the pass sends one ShowFailure holding every failed candidate, once per session")
    func noWinnerSendsEveryFailedCandidate() async throws {
        let repository = InappShowFailureDatabaseRepositoryMock()
        let facade = realFacade(repository)
        let downloads = Downloads([Self.urlFirst: failure("first failed"),
                                   Self.urlSecond: failure("second failed")])

        _ = try await select(twoByUrlCandidates, downloads: downloads, dataFacade: facade)
        _ = try await select(twoByUrlCandidates, downloads: downloads, dataFacade: facade)

        let batches = try await sentBatches(repository, reaching: 1)
        #expect(batches.count == 1)
        let reason = InAppShowFailureReason.dynamicParamsLoadingFailed.rawValue
        #expect(batches.first == [.init(inappId: Id.first, failureReason: reason, errorDetails: "first failed", tags: ["t": "one"]),
                                  .init(inappId: Id.second, failureReason: reason, errorDetails: "second failed", tags: ["t": "two"])])
    }

    @Test("A later winner drops the buffer, so a following pass with no winner sends only its own failures")
    func laterWinnerSendsNothing() async throws {
        let repository = InappShowFailureDatabaseRepositoryMock()
        let facade = realFacade(repository)

        _ = try await select(twoByUrlCandidates,
                             downloads: Downloads([Self.urlFirst: failure("dropped"),
                                                   Self.urlSecond: .success(["b": .string("2")])]),
                             dataFacade: facade)
        _ = try await select([Self.inapp(id: Id.third, strategy: Self.byUrl(Self.urlThird))],
                             downloads: Downloads([Self.urlThird: failure("third failed")]),
                             dataFacade: facade)

        let batches = try await sentBatches(repository, reaching: 1)
        #expect(batches.map { $0.map(\.inappId) } == [[Id.third]])
    }

    @Test("A candidate without a strategy wins at once and nothing is downloaded")
    func noStrategyWinsWithoutDownload() async throws {
        let downloads = Downloads([:])

        let result = try await select([Self.inapp(id: Id.first, strategy: nil),
                                       Self.inapp(id: Id.second, strategy: Self.byUrl(Self.urlSecond))],
                                      downloads: downloads)

        #expect(result.inapp?.inAppId == Id.first)
        #expect(downloads.urls.isEmpty)
    }

    @Test("A by-operation candidate is skipped and the next one wins")
    func byOperationIsSkipped() async throws {
        let downloads = Downloads([:])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byOperation),
                                       Self.inapp(id: Id.second, strategy: nil)],
                                      downloads: downloads)

        #expect(result.inapp?.inAppId == Id.second)
        #expect(downloads.urls.isEmpty)
    }

    @Test("A by-operation candidate alone leaves the place empty, not failed")
    func byOperationAloneIsEmpty() async throws {
        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byOperation)], downloads: Downloads([:]))

        #expect(result == .decided(nil))
    }

    @Test("A loaded by-url candidate wins with the file values")
    func byUrlWins() async throws {
        let downloads = Downloads([Self.urlFirst: .success(["html": .string("<b/>")])])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst))], downloads: downloads)

        #expect(result.inapp?.inAppId == Id.first)
        guard case .decided(_, let loaded) = result else { Issue.record("not decided"); return }
        #expect(loaded == ["html": .string("<b/>")])
        #expect(downloads.urls == [Self.urlFirst])
    }

    @Test("The first candidate wins and later ones are not downloaded")
    func laterCandidatesAreNotDownloaded() async throws {
        let downloads = Downloads([Self.urlFirst: .success(["a": .string("1")]),
                                   Self.urlSecond: .success(["a": .string("2")])])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                                       Self.inapp(id: Id.second, strategy: Self.byUrl(Self.urlSecond))],
                                      downloads: downloads)

        #expect(result.inapp?.inAppId == Id.first)
        #expect(downloads.urls == [Self.urlFirst])
    }

    @Test("A failed download moves to the next by-url candidate, which then wins with its own values")
    func failedDownloadFallsToNextByUrl() async throws {
        let downloads = Downloads([Self.urlFirst: failure(),
                                   Self.urlSecond: .success(["b": .string("2")])])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                                       Self.inapp(id: Id.second, strategy: Self.byUrl(Self.urlSecond))],
                                      downloads: downloads)

        guard case .decided(let inapp, let loaded) = result else { Issue.record("not decided"); return }
        #expect(inapp?.inAppId == Id.second)
        #expect(loaded == ["b": .string("2")])
        #expect(downloads.urls == [Self.urlFirst, Self.urlSecond])
    }

    @Test("A failed download falls through a by-operation candidate to a plain one")
    func failedDownloadFallsToPlain() async throws {
        let downloads = Downloads([Self.urlFirst: failure()])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                                       Self.inapp(id: Id.second, strategy: Self.byOperation),
                                       Self.inapp(id: Id.third, strategy: nil)],
                                      downloads: downloads)

        guard case .decided(let inapp, let loaded) = result else { Issue.record("not decided"); return }
        #expect(inapp?.inAppId == Id.third)
        #expect(loaded.isEmpty)
    }

    @Test("A download that never answers fails the candidate after the timeout")
    func timeoutFailsTheCandidate() async throws {
        let downloads = Downloads([:])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst), tags: #"{ "k": "v" }"#)],
                                      downloads: downloads,
                                      timeout: 0.05)

        guard case .dynamicParamsFailed(let id, _, _) = result else { Issue.record("not failed: \(result)"); return }
        #expect(id == Id.first)
        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first])
    }

    @Test("When every download fails the place fails with the FIRST candidate's id, tags and details")
    func allFailedReportsTheFirst() async throws {
        let downloads = Downloads([Self.urlFirst: failure("first failed"),
                                   Self.urlSecond: failure("second failed")])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst), tags: #"{ "t": "one" }"#),
                                       Self.inapp(id: Id.second, strategy: Self.byUrl(Self.urlSecond), tags: #"{ "t": "two" }"#)],
                                      downloads: downloads)

        #expect(result == .dynamicParamsFailed(inAppId: Id.first, tags: ["t": "one"], failure: DynamicParamsLoadFailure(kind: .network, details: "first failed")))
        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first, Id.second])
    }

    @Test("A failed by-url candidate followed by only a by-operation one still fails the place")
    func failedThenByOperationFails() async throws {
        let downloads = Downloads([Self.urlFirst: failure("nope")])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                                       Self.inapp(id: Id.second, strategy: Self.byOperation)],
                                      downloads: downloads)

        #expect(result == .dynamicParamsFailed(inAppId: Id.first, tags: nil, failure: DynamicParamsLoadFailure(kind: .network, details: "nope")))
        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first])
    }

    @Test("A failed by-url candidate, then a candidate cut by a targeting fetch failure, leaves the place unchecked")
    func failedThenFetchFailureIsTargetingUnavailable() async throws {
        facade.cutByFetchFailure = true
        let downloads = Downloads([Self.urlFirst: failure("first failed")])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                                       Self.inapp(id: Id.second, strategy: nil, targeting: Self.unmetSegment)],
                                      downloads: downloads)

        #expect(result == .targetingUnavailable)
        #expect(downloads.urls == [Self.urlFirst])
        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first])
    }

    @Test("A by-url winner beats a targeting fetch failure that cut another candidate")
    func winnerBeatsFetchFailure() async throws {
        facade.cutByFetchFailure = true
        let downloads = Downloads([Self.urlFirst: .success(["a": .string("1")])])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                                       Self.inapp(id: Id.second, strategy: nil, targeting: Self.unmetSegment)],
                                      downloads: downloads)

        guard case .decided(let inapp, let loaded) = result else { Issue.record("not decided: \(result)"); return }
        #expect(inapp?.inAppId == Id.first)
        #expect(loaded == ["a": .string("1")])
    }

    @Test("No candidates at all is an empty place")
    func noCandidatesIsEmpty() async throws {
        let result = try await select([Self.inapp(id: Id.first, strategy: nil, place: "another-place")], downloads: Downloads([:]))

        #expect(result == .decided(nil))
    }

    @Test("When a substitute wins the buffered dynamic params failure is discarded, not sent")
    func substituteWinReportsNoFailure() async throws {
        let downloads = Downloads([Self.urlFirst: failure(),
                                   Self.urlSecond: .success(["b": .string("2")])])

        _ = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                              Self.inapp(id: Id.second, strategy: Self.byUrl(Self.urlSecond))],
                             downloads: downloads)

        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first])
        #expect(facade.discardCollectedFailuresCalls == 1)
        #expect(facade.sendCollectedFailuresCalls == 0)
    }

    @Test("Inapp.Targeting once per place goes to the final winner, not to the first targeted candidate")
    func targetingGoesToTheFinalWinner() async throws {
        let downloads = Downloads([Self.urlFirst: failure()])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                                       Self.inapp(id: Id.second, strategy: nil)],
                                      downloads: downloads)

        #expect(result.inapp?.inAppId == Id.second)
        #expect(SessionTemporaryStorage.shared.ledger.placeTargetedInappId[Id.place] == Id.second)
    }

    @Test("A succeeding first candidate takes the place's targeting")
    func targetingGoesToTheLoadedFirst() async throws {
        let downloads = Downloads([Self.urlFirst: .success(["a": .string("1")])])

        _ = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst)),
                              Self.inapp(id: Id.second, strategy: nil)],
                             downloads: downloads)

        #expect(SessionTemporaryStorage.shared.ledger.placeTargetedInappId[Id.place] == Id.first)
    }

    @Test("An overlay with a by-url strategy is not downloaded by the place selection")
    func overlaysAreNotTouched() async throws {
        let downloads = Downloads([:])

        let result = try await select([Self.inapp(id: Id.first, strategy: Self.byUrl(Self.urlFirst), place: nil)],
                                      downloads: downloads)

        #expect(result == .decided(nil))
        #expect(downloads.urls.isEmpty)
    }
}

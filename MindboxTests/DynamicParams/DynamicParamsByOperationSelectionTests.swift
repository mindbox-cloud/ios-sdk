//
//  DynamicParamsByOperationSelectionTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 23.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import QuartzCore
import Testing
import class MindboxLogger.Locked
@_spi(Internal) @testable import Mindbox

@Suite("By-operation dynamic params in the selection")
struct DynamicParamsByOperationSelectionTests {

    private enum Id {
        static let first = "11111111-1111-1111-1111-111111111111"
        static let second = "22222222-2222-2222-2222-222222222222"
        static let third = "33333333-3333-3333-3333-333333333333"
        static let place = "by-operation-place"
        static let secondPlace = "second-by-operation-place"
    }

    private static let personal: DynamicParamsLoadResult = .success(["html": .string("<p>personal</p>")])

    private let center = NotificationCenter()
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

    // MARK: - Helpers

    private static func inapp(_ id: String, operation: String? = nil, at place: String? = nil) -> String {
        let field = operation.map { #", "dynamicParamsLoadingStrategy": \#(ByOperationStub.json(operation: $0))"# } ?? ""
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
        return filter.candidates(from: try JSONDecoder().decode(ConfigResponse.self, from: Data(json.utf8)))
    }

    private func preloader(_ loaders: OperationLoaders) -> DynamicParamsPreloader {
        DynamicParamsPreloader(notificationCenter: center, makeByOperationLoader: loaders.make)
    }

    private func mapper(_ loaders: OperationLoaders,
                        dataFacade: InAppConfigurationDataFacadeProtocol? = nil,
                        now: @escaping () -> TimeInterval = { CACurrentMediaTime() }) -> InappMapper {
        InappMapper(targetingChecker: DI.injectOrFail(InAppTargetingCheckerProtocol.self),
                    inappFilterService: filter,
                    dataFacade: dataFacade ?? facade,
                    dynamicParamsPreloader: preloader(loaders),
                    now: now)
    }

    private func trigger(_ mapper: InappMapper, _ candidates: ConfigCandidates) async -> InAppFormData? {
        await withCheckedContinuation { continuation in
            mapper.handleInapps(nil, candidates) { continuation.resume(returning: $0) }
        }
    }

    private func select(_ mapper: InappMapper, _ candidates: ConfigCandidates, at place: String = Id.place) async -> EmbeddedPlaceSelection {
        await withCheckedContinuation { continuation in
            mapper.selectInappForPlace(place, trigger: nil, candidates) { continuation.resume(returning: $0) }
        }
    }

    private func waitUntilAsked(_ loader: HeldDynamicParamsLoader) async -> Bool {
        await pollUntil(deadline: 5, value: { loader.isWaiting }, condition: { $0 })
    }

    private func endSession() {
        SessionTemporaryStorage.shared.$ledger.mutate { $0.isSessionEnding = true }
        center.post(name: .shouldDiscardInapps, object: nil)
    }

    private func failed(_ details: String, _ kind: DynamicParamsLoadFailure.Kind = .content) -> HeldDynamicParamsLoader {
        HeldDynamicParamsLoader(result: .failure(DynamicParamsLoadFailure(kind: kind, details: details)))
    }

    private struct SentFailures: Decodable {
        struct Failure: Decodable { let inappId: String }
        let errors: [Failure]
    }

    private func sentBatches(_ repository: InappShowFailureDatabaseRepositoryMock, reaching expected: Int) async throws -> [[String]] {
        _ = await pollUntil(deadline: 2, value: { repository.createdEvents.count }, condition: { $0 >= expected })
        try await Task.sleep(nanoseconds: 50_000_000)
        return try repository.createdEvents.map {
            try JSONDecoder().decode(SentFailures.self, from: Data($0.body.utf8)).errors.map(\.inappId)
        }
    }

    private func realFacade(_ repository: InappShowFailureDatabaseRepositoryMock) -> InAppConfigurationDataFacade {
        InAppConfigurationDataFacade(segmentationService: MockSegmentationService(),
                                     targetingChecker: DI.injectOrFail(InAppTargetingCheckerProtocol.self),
                                     imageService: DI.injectOrFail(ImageDownloadServiceProtocol.self),
                                     tracker: DI.injectOrFail(InAppMessagesTracker.self),
                                     failureManager: InappShowFailureManager(databaseRepository: repository,
                                                                             featureToggleManager: FeatureToggleManager()))
    }

    // MARK: - Selection

    @Test("An in-app wins the trigger with the values of its operation")
    func inappWinsWithItsValues() async throws {
        let loaders = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personal)])

        let formData = await trigger(mapper(loaders), try candidates([Self.inapp(Id.first, operation: "Op"), Self.inapp(Id.second)]))

        #expect(formData?.inAppId == Id.first)
        #expect(formData?.extraParams == ["html": .string("<p>personal</p>")])
    }

    private static let warnings = [InappShowWarning(reason: .ticketProviderTimeout, details: nil)]

    private static let personalWithWarnings: DynamicParamsLoadResult = .success(["html": .string("<p>personal</p>")], warnings: warnings)

    @Test("An in-app wins the trigger with the warnings of its own ticket request")
    func inappWinsWithItsWarnings() async throws {
        let warned = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personalWithWarnings)])
        let clean = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personal)])
        let config = try candidates([Self.inapp(Id.first, operation: "Op")])

        #expect(await trigger(mapper(warned), config)?.warnings == Self.warnings)
        #expect(await trigger(mapper(clean), config)?.warnings == [])
    }

    @Test("A block gets the warnings of its own ticket request in its content")
    func blockGetsItsWarnings() async throws {
        let loaders = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personalWithWarnings)])

        let selection = await select(mapper(loaders), try candidates([Self.inapp(Id.first, operation: "Op", at: Id.place)]))

        #expect(EmbeddedBlockResolver.resolution(from: selection, place: Id.place).content?.warnings == Self.warnings)
    }

    @Test("Show by id builds the in-app with the warnings of its ticket request")
    func showByIdCarriesWarnings() async throws {
        let loaders = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personalWithWarnings)])

        let formData = await build(Id.first, loaders, params: [:], from: try candidates([Self.inapp(Id.first, operation: "Op")]))

        #expect(formData?.warnings == Self.warnings)
    }

    // MARK: - Wait for the app to return

    private func selectWithWait(_ mapper: InappMapper, _ candidates: ConfigCandidates) async -> (selection: EmbeddedPlaceSelection, uncountedWait: TimeInterval) {
        await withCheckedContinuation { continuation in
            mapper.selectInappForPlace(Id.place, trigger: nil, candidates) { continuation.resume(returning: ($0, $1)) }
        }
    }

    @Test("The trigger's winner carries every wait for the app of its pass, the dropped candidate's too")
    func triggerWinnerCarriesEveryWait() async throws {
        let loaders = OperationLoaders(["Lost": HeldDynamicParamsLoader(result: .failure(.init(kind: .content, details: "nope")), appReturnWait: 10),
                                        "Op": HeldDynamicParamsLoader(result: Self.personal, appReturnWait: 5)])

        let formData = await trigger(mapper(loaders, now: { 0 }), try candidates([Self.inapp(Id.first, operation: "Lost"),
                                                                      Self.inapp(Id.second, operation: "Op")]))

        #expect(formData?.inAppId == Id.second)
        #expect(formData?.uncountedWait == 15)
    }

    @Test("An ordinary in-app that wins after a dropped candidate carries the wait of that candidate")
    func ordinaryWinnerCarriesTheDroppedWait() async throws {
        let loaders = OperationLoaders(["Lost": HeldDynamicParamsLoader(result: .failure(.init(kind: .content, details: "nope")), appReturnWait: 10)])

        let formData = await trigger(mapper(loaders, now: { 0 }), try candidates([Self.inapp(Id.first, operation: "Lost"), Self.inapp(Id.second)]))

        #expect(formData?.inAppId == Id.second)
        #expect(formData?.uncountedWait == 10)
    }

    @Test("An in-app without a strategy carries no wait")
    func ordinaryInappCarriesNoWait() async throws {
        let formData = await trigger(mapper(OperationLoaders(), now: { 0 }), try candidates([Self.inapp(Id.first)]))

        #expect(formData?.inAppId == Id.first)
        #expect(formData?.uncountedWait == 0)
    }

    @Test("A place is answered with every wait for the app of its pass")
    func placeAnsweredWithEveryWait() async throws {
        let loaders = OperationLoaders(["Lost": HeldDynamicParamsLoader(result: .failure(.init(kind: .content, details: "nope")), appReturnWait: 10),
                                        "Op": HeldDynamicParamsLoader(result: Self.personal, appReturnWait: 5)])

        let answer = await selectWithWait(mapper(loaders), try candidates([Self.inapp(Id.first, operation: "Lost", at: Id.place),
                                                                           Self.inapp(Id.second, operation: "Op", at: Id.place)]))

        #expect(answer.selection.inapp?.inAppId == Id.second)
        #expect(answer.uncountedWait == 15)
    }

    @Test("Show by id builds the in-app with the wait for the app of its ticket request")
    func showByIdCarriesTheWait() async throws {
        let loaders = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personal, appReturnWait: 15)])

        let formData = await build(Id.first, loaders, params: [:], from: try candidates([Self.inapp(Id.first, operation: "Op")]))

        #expect(formData?.uncountedWait == 15)
    }

    @Test("An ordinary in-app ahead wins and no operation is sent")
    func ordinaryAheadSendsNothing() async throws {
        let loaders = OperationLoaders()

        let formData = await trigger(mapper(loaders), try candidates([Self.inapp(Id.first), Self.inapp(Id.second, operation: "Op")]))

        #expect(formData?.inAppId == Id.first)
        #expect(loaders.operations.isEmpty)
    }

    @Test("A failed operation passes the trigger to the next candidate and reports nothing")
    func failedOperationPassesTheTrigger() async throws {
        let loaders = OperationLoaders(["Op": failed("nope")])

        let formData = await trigger(mapper(loaders), try candidates([Self.inapp(Id.first, operation: "Op"), Self.inapp(Id.second)]))

        #expect(formData?.inAppId == Id.second)
        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first])
        #expect(facade.discardCollectedFailuresCalls == 1)
        #expect(facade.sendCollectedFailuresCalls == 0)
    }

    @Test("A block wins its place with the values of its operation")
    func blockWinsWithItsValues() async throws {
        let loaders = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personal)])

        let selection = await select(mapper(loaders), try candidates([Self.inapp(Id.first, operation: "Op", at: Id.place)]))

        guard case .decided(let inapp, let loaded, _) = selection else { Issue.record("not decided: \(selection)"); return }
        #expect(inapp?.inAppId == Id.first)
        #expect(loaded == ["html": .string("<p>personal</p>")])
    }

    @Test("A failed operation passes the place to the next block")
    func failedOperationPassesThePlace() async throws {
        let loaders = OperationLoaders(["Op": failed("nope")])

        let selection = await select(mapper(loaders), try candidates([Self.inapp(Id.first, operation: "Op", at: Id.place),
                                                                      Self.inapp(Id.second, at: Id.place)]))

        #expect(selection.inapp?.inAppId == Id.second)
    }

    @Test("A place with nobody left fails with the first failure")
    func placeFails() async throws {
        let loaders = OperationLoaders(["Op": failed("nope", .network)])

        let selection = await select(mapper(loaders), try candidates([Self.inapp(Id.first, operation: "Op", at: Id.place)]))

        #expect(selection == .dynamicParamsFailed(inAppId: Id.first, tags: nil, failure: DynamicParamsLoadFailure(kind: .network, details: "nope")))
    }

    @Test("A page is offered a by-operation in-app like any other")
    func pageIsOfferedTheInapp() async throws {
        let config = try candidates([Self.inapp(Id.first, operation: "Op"), Self.inapp(Id.second)])

        let ids = await withCheckedContinuation { continuation in
            mapper(OperationLoaders()).getShowableInappIds([Id.first, Id.second], askedBy: Id.third, config) {
                continuation.resume(returning: $0)
            }
        }

        #expect(ids == [Id.first, Id.second])
    }

    // MARK: - Waiting side by side

    @Test("A block does not wait for an in-app that is still waiting for its values")
    func blockDoesNotWaitForTheInapp() async throws {
        let held = HeldDynamicParamsLoader()
        let mapper = mapper(OperationLoaders(["Op": held]))
        let overlay = try candidates([Self.inapp(Id.first, operation: "Op")])
        let block = try candidates([Self.inapp(Id.second, at: Id.place)])

        async let formData = trigger(mapper, overlay)
        #expect(await waitUntilAsked(held))

        #expect(await select(mapper, block).inapp?.inAppId == Id.second)
        #expect(held.isWaiting)

        held.answer(Self.personal)
        #expect(await formData?.inAppId == Id.first)
    }

    @Test("An in-app does not wait for a block, and places do not wait for each other")
    func placesWaitSideBySide() async throws {
        let first = HeldDynamicParamsLoader()
        let second = HeldDynamicParamsLoader()
        let mapper = mapper(OperationLoaders(["First": first, "Second": second]))
        let blocks = try candidates([Self.inapp(Id.first, operation: "First", at: Id.place),
                                     Self.inapp(Id.second, operation: "Second", at: Id.secondPlace)])
        let overlay = try candidates([Self.inapp(Id.third)])

        async let firstPlace = select(mapper, blocks, at: Id.place)
        async let secondPlace = select(mapper, blocks, at: Id.secondPlace)
        #expect(await waitUntilAsked(first))
        #expect(await waitUntilAsked(second))
        #expect(await trigger(mapper, overlay)?.inAppId == Id.third)

        second.answer(Self.personal)
        #expect(await secondPlace.inapp?.inAppId == Id.second)
        first.answer(Self.personal)
        #expect(await firstPlace.inapp?.inAppId == Id.first)
    }

    @Test("The next trigger waits until the in-app of the previous one has its values")
    func triggersStayInOrder() async throws {
        let held = HeldDynamicParamsLoader()
        let mapper = mapper(OperationLoaders(["Op": held]))
        let answered = Locked<[String?]>(wrappedValue: [])
        let first = try candidates([Self.inapp(Id.first, operation: "Op")])
        let second = try candidates([Self.inapp(Id.second)])

        mapper.handleInapps(nil, first) { formData in answered.mutate { $0.append(formData?.inAppId) } }
        mapper.handleInapps(nil, second) { formData in answered.mutate { $0.append(formData?.inAppId) } }
        #expect(await waitUntilAsked(held))
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(answered.wrappedValue.isEmpty)

        held.answer(Self.personal)
        _ = await pollUntil(deadline: 5, value: { answered.wrappedValue.count }, condition: { $0 == 2 })
        #expect(answered.wrappedValue == [Id.first, Id.second])
    }

    @Test("A new trigger is timed from its own turn: the time it stood behind the previous trigger is left out")
    func newTriggerIsTimedFromItsTurn() async throws {
        let held = HeldDynamicParamsLoader()
        let clock = Locked<TimeInterval>(wrappedValue: 100)
        let mapper = mapper(OperationLoaders(["Op": held]), now: { clock.wrappedValue })
        let answered = Locked<[InAppFormData?]>(wrappedValue: [])

        mapper.handleInapps(nil, try candidates([Self.inapp(Id.first, operation: "Op")])) { formData in answered.mutate { $0.append(formData) } }
        #expect(await waitUntilAsked(held))
        mapper.handleInapps(nil, try candidates([Self.inapp(Id.second)])) { formData in answered.mutate { $0.append(formData) } }
        clock.mutate { $0 += 20 }

        held.answer(Self.personal)
        _ = await pollUntil(deadline: 5, value: { answered.wrappedValue.count }, condition: { $0 == 2 })

        #expect(answered.wrappedValue.map { $0?.inAppId } == [Id.first, Id.second])
        #expect(answered.wrappedValue.map { $0?.uncountedWait } == [0, 20])
    }

    @Test("A trigger that stood in line while the session ended selects nothing, an ordinary in-app included")
    func queuedTriggerOfAnEndedSessionSelectsNothing() async throws {
        let held = HeldDynamicParamsLoader()
        let mapper = mapper(OperationLoaders(["Op": held]))
        let answered = Locked<[InAppFormData?]>(wrappedValue: [])

        mapper.handleInapps(nil, try candidates([Self.inapp(Id.first, operation: "Op")])) { formData in answered.mutate { $0.append(formData) } }
        #expect(await waitUntilAsked(held))
        mapper.handleInapps(nil, try candidates([Self.inapp(Id.second)])) { formData in answered.mutate { $0.append(formData) } }

        endSession()
        _ = await pollUntil(deadline: 5, value: { answered.wrappedValue.count }, condition: { $0 == 2 })

        #expect(answered.wrappedValue.map { $0?.inAppId } == [nil, nil])
    }

    @Test("A pass that waits keeps its failures apart from the passes that go ahead")
    func failuresStayWithTheirPass() async throws {
        let repository = InappShowFailureDatabaseRepositoryMock()
        let held = HeldDynamicParamsLoader()
        let mapper = mapper(OperationLoaders(["Fails": failed("a"), "Held": held, "BlockFails": failed("c")]),
                            dataFacade: realFacade(repository))
        let overlays = try candidates([Self.inapp(Id.first, operation: "Fails"), Self.inapp(Id.second, operation: "Held")])
        let block = try candidates([Self.inapp(Id.third, operation: "BlockFails", at: Id.place)])

        async let formData = trigger(mapper, overlays)
        #expect(await waitUntilAsked(held))
        _ = await select(mapper, block)
        #expect(try await sentBatches(repository, reaching: 1) == [[Id.third]])

        held.answer(.failure(DynamicParamsLoadFailure(kind: .network, details: "b")))
        #expect(await formData == nil)
        #expect(try await sentBatches(repository, reaching: 2) == [[Id.third], [Id.first, Id.second]])
    }

    // MARK: - The end of the session

    @Test("The end of the session stops the trigger: nobody else is tried, nothing is sent")
    func sessionEndStopsTheTrigger() async throws {
        let held = HeldDynamicParamsLoader()
        let loaders = OperationLoaders(["Fails": failed("a"), "Held": held])
        let config = try candidates([Self.inapp(Id.first, operation: "Fails"),
                                     Self.inapp(Id.second, operation: "Held"),
                                     Self.inapp(Id.third)])

        async let formData = trigger(mapper(loaders), config)
        #expect(await waitUntilAsked(held))
        endSession()

        #expect(await formData == nil)
        #expect(held.cancelCount == 1)
        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first])
        #expect(facade.sendCollectedFailuresCalls == 0)
        #expect(facade.trackTargetingCalls.isEmpty)
    }

    @Test("The end of the session stops the place: nobody else is tried, nothing is vouched for")
    func sessionEndStopsThePlace() async throws {
        let held = HeldDynamicParamsLoader()
        let loaders = OperationLoaders(["Held": held, "Next": HeldDynamicParamsLoader(result: Self.personal)])
        let config = try candidates([Self.inapp(Id.first, operation: "Held", at: Id.place),
                                     Self.inapp(Id.second, operation: "Next", at: Id.place)])

        async let selection = select(mapper(loaders), config)
        #expect(await waitUntilAsked(held))
        endSession()

        #expect(await selection == .decided(nil))
        #expect(loaders.operations == ["Held"])
        #expect(facade.sendCollectedFailuresCalls == 0)
        #expect(facade.trackTargetingCalls.isEmpty)
    }

    @Test("A stopped trigger does not hold the next one")
    func stoppedTriggerLetsTheNextGo() async throws {
        let held = HeldDynamicParamsLoader()
        let mapper = mapper(OperationLoaders(["Held": held]))

        async let stopped = trigger(mapper, try candidates([Self.inapp(Id.first, operation: "Held")]))
        #expect(await waitUntilAsked(held))
        endSession()
        #expect(try await stopped == nil)
        SessionTemporaryStorage.shared.erase()

        #expect(await trigger(mapper, try candidates([Self.inapp(Id.second)]))?.inAppId == Id.second)
    }

    // MARK: - Show by id

    private func build(_ id: String, _ loaders: OperationLoaders, params: [String: JSONValue], from config: ConfigCandidates) async -> InAppFormData? {
        let builder = RequestedInappBuilder(inappFilterService: filter, dataFacade: facade, dynamicParamsPreloader: preloader(loaders))
        return await withCheckedContinuation { continuation in
            builder.build(id, params: params, from: config) { [builder] in
                _ = builder
                continuation.resume(returning: try? $0.get())
            }
        }
    }

    @Test("Show by id builds the in-app with the values of the operation over the params of the page")
    func showByIdLoadsTheValues() async throws {
        let loaders = OperationLoaders(["Op": HeldDynamicParamsLoader(result: Self.personal)])

        let formData = await build(Id.first, loaders,
                                   params: ["html": .string("page"), "keep": .int(1)],
                                   from: try candidates([Self.inapp(Id.first, operation: "Op")]))

        #expect(formData?.extraParams == ["html": .string("<p>personal</p>"), "keep": .int(1)])
    }

    @Test("A show by id that waits for its values holds neither a plain show nor another one with an operation")
    func showsByIdDoNotWaitForEachOther() async throws {
        let held = HeldDynamicParamsLoader()
        let builder = RequestedInappBuilder(inappFilterService: filter,
                                            dataFacade: facade,
                                            dynamicParamsPreloader: preloader(OperationLoaders(["Held": held, "Ready": HeldDynamicParamsLoader(result: Self.personal)])))
        let config = try candidates([Self.inapp(Id.first, operation: "Held"),
                                     Self.inapp(Id.second),
                                     Self.inapp(Id.third, operation: "Ready")])
        let built = Locked<[String?]>(wrappedValue: [])

        builder.build(Id.first, params: [:], from: config) { result in built.mutate { $0.append(try? result.get().inAppId) } }
        #expect(await waitUntilAsked(held))
        builder.build(Id.second, params: [:], from: config) { result in built.mutate { $0.append(try? result.get().inAppId) } }
        builder.build(Id.third, params: [:], from: config) { result in built.mutate { $0.append(try? result.get().inAppId) } }
        _ = await pollUntil(deadline: 2, value: { built.wrappedValue.count }, condition: { $0 == 2 })
        #expect(Set(built.wrappedValue) == [Id.second, Id.third])

        held.answer(Self.personal)
        _ = await pollUntil(deadline: 5, value: { built.wrappedValue.count }, condition: { $0 == 3 })
        #expect(built.wrappedValue.last == Id.first)
    }

    @Test("Show by id fails with its operation and reports the failure at once")
    func showByIdFails() async throws {
        let builder = RequestedInappBuilder(inappFilterService: filter,
                                            dataFacade: facade,
                                            dynamicParamsPreloader: preloader(OperationLoaders(["Op": failed("nope")])))
        let config = try candidates([Self.inapp(Id.first, operation: "Op")])

        let failure = await withCheckedContinuation { continuation in
            builder.build(Id.first, params: [:], from: config) { result in
                guard case .failure(let failure) = result else { return continuation.resume(returning: RequestedInappFailure?.none) }
                continuation.resume(returning: failure)
            }
        }

        #expect(failure == .dynamicParamsNotLoaded)
        #expect(facade.dynamicParamsFailures.map(\.inappId) == [Id.first])
        #expect(facade.dynamicParamsFailures.first?.report == .atOnce)
    }

    @Test("The end of the session stops the show by id and reports nothing")
    func sessionEndStopsTheShowById() async throws {
        let held = HeldDynamicParamsLoader()
        let builder = RequestedInappBuilder(inappFilterService: filter,
                                            dataFacade: facade,
                                            dynamicParamsPreloader: preloader(OperationLoaders(["Held": held])))
        let config = try candidates([Self.inapp(Id.first, operation: "Held")])

        async let isShown = withCheckedContinuation { continuation in
            builder.build(Id.first, params: [:], from: config) { continuation.resume(returning: (try? $0.get()) != nil) }
        }
        #expect(await waitUntilAsked(held))
        endSession()
        _ = await pollUntil(deadline: 1, value: { held.cancelCount }, condition: { $0 == 1 })
        #expect(held.cancelCount == 1)
        held.answer(.failure(DynamicParamsLoadFailure(kind: .network, details: "late")))

        #expect(await isShown == false)
        #expect(facade.dynamicParamsFailures.isEmpty)
    }
}

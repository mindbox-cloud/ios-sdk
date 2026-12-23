//
//  InappMapper.swift
//  Mindbox
//
//  Created by vailence on 12.11.2024.
//  Copyright © 2024 Mindbox. All rights reserved.
//

import UIKit
import Foundation
import MindboxLogger

protocol InappMapperProtocol {
    func handleInapps(_ event: ApplicationEvent?,
                      _ candidates: ConfigCandidates,
                      _ completion: @escaping (InAppFormData?) -> Void)
    func selectInappForPlace(_ place: String,
                             trigger: ApplicationEvent?,
                             _ candidates: ConfigCandidates,
                             _ completion: @escaping (EmbeddedPlaceSelection) -> Void)
    func getShowableInappIds(_ ids: [String],
                             askedBy requesterInappId: String,
                             _ candidates: ConfigCandidates,
                             _ completion: @escaping ([String]) -> Void)
}

class InappMapper: InappMapperProtocol {

    private var targetingChecker: InAppTargetingCheckerProtocol
    private let inappFilterService: InappFilterProtocol
    private let dataFacade: InAppConfigurationDataFacadeProtocol
    private let formBuilder: InappFormBuilder
    private let dynamicParamsPreloader: DynamicParamsPreloader

    @Locked private var shownInappIDWithHashValue: [String: Int] = [:]

    private let passQueue = DispatchQueue(label: "com.Mindbox.inAppMapper.passQueue")
    private let targetingQueue = DispatchQueue(label: "com.Mindbox.inAppMapper.targetingQueue")

    init(targetingChecker: InAppTargetingCheckerProtocol,
         inappFilterService: InappFilterProtocol,
         dataFacade: InAppConfigurationDataFacadeProtocol,
         dynamicParamsPreloader: DynamicParamsPreloader = DynamicParamsPreloader()) {
        self.targetingChecker = targetingChecker
        self.inappFilterService = inappFilterService
        self.dataFacade = dataFacade
        self.dynamicParamsPreloader = dynamicParamsPreloader
        self.formBuilder = InappFormBuilder(dataFacade: dataFacade,
                                            imageFailures: .bufferedForThePass,
                                            dynamicParamsPreloader: dynamicParamsPreloader)
    }

    // MARK: - Entry points

    func handleInapps(_ event: ApplicationEvent?,
                      _ candidates: ConfigCandidates,
                      _ completion: @escaping (InAppFormData?) -> Void) {
        runPass("the trigger", event: event) { finish in
            self.withTargeting(event) { release in
                self.evaluate(self.triggerQuery(event, candidates), event: event) { verdict in
                    release()
                    self.buildFirstShowable(verdict, event: event) { formData in
                        self.withTargeting(event) { release in
                            self.evaluate(self.catchUpQuery(event, candidates), event: event) { catchUp in
                                self.vouchCatchUp(catchUp, event: event)
                                release()
                                finish(formData != nil)
                                completion(formData)
                            }
                        }
                    }
                }
            }
        }
    }

    func selectInappForPlace(_ place: String,
                             trigger: ApplicationEvent?,
                             _ candidates: ConfigCandidates,
                             _ completion: @escaping (EmbeddedPlaceSelection) -> Void) {
        runPass("place '\(place)'", event: trigger) { finish in
            self.withTargeting(trigger) { release in
                self.evaluate(self.placeQuery(place, candidates), event: trigger) { verdict, cutByFetchFailure in
                    self.evaluate(self.placeTargetingQuery(place, candidates), event: trigger) { targeted in
                        release()

                        DispatchQueue.global().async {
                            let outcome = self.pickForPlace(from: verdict, at: place)
                            self.vouch(targeted, winner: outcome.winner, at: place)
                            finish(outcome.winner != nil)
                            completion(self.selection(for: outcome, cutByFetchFailure: cutByFetchFailure))
                        }
                    }
                }
            }
        }
    }

    func getShowableInappIds(_ ids: [String],
                             askedBy requesterInappId: String,
                             _ candidates: ConfigCandidates,
                             _ completion: @escaping ([String]) -> Void) {
        Logger.common(message: "[InappMapper] A page of in-app \(requesterInappId) asks about \(ids.count) in-app(s)",
                      level: .debug, category: .inAppMessages)
        withTargeting(nil) { release in
            self.evaluate(self.pageQuery(ids, candidates), event: nil) { verdict in
                self.evaluate(self.pageTargetingQuery(ids, candidates), event: nil) { offered in
                    self.vouchOffers(offered, by: requesterInappId)
                    release()
                    completion(verdict.filter { !self.skipsDynamicParams($0) }.map(\.inAppId))
                }
            }
        }
    }

    // MARK: - The pass

    private func runPass(_ label: String,
                         event: ApplicationEvent?,
                         _ body: @escaping (_ finish: @escaping (_ selected: Bool) -> Void) -> Void) {
        passQueue.async {
            Logger.common(message: "[InappMapper] Pass for \(label) by event: \(event?.name ?? "start")",
                          level: .debug, category: .inAppMessages)

            Self.hold("The pass for \(label)") { release in
                let finished = Locked(wrappedValue: false)
                body { selected in
                    guard !finished.exchange(true) else {
                        assertionFailure("[InappMapper] The pass for \(label) tried to finish twice")
                        return
                    }

                    if selected {
                        self.dataFacade.discardCollectedFailures()
                    } else {
                        self.dataFacade.sendCollectedFailures()
                    }
                    release()
                }
            }
        }
    }

    private func withTargeting(_ event: ApplicationEvent?,
                               _ work: @escaping (_ release: @escaping () -> Void) -> Void) {
        targetingQueue.async {
            self.targetingChecker.event = event
            Self.hold("The targeting for event \(event?.name ?? "start")", work)
        }
    }

    private static func hold(_ label: String, _ work: (_ release: @escaping () -> Void) -> Void) {
        let group = DispatchGroup()
        group.enter()
        let released = Locked(wrappedValue: false)

        work {
            guard !released.exchange(true) else {
                assertionFailure("[InappMapper] \(label) was released twice")
                return
            }
            group.leave()
        }

        group.wait()
    }

    private struct TargetingQuery {

        let label: String

        let prepares: () -> [InApp]

        let candidates: (PreparationContext) -> [InApp]

        let fetchesDependencies: Bool

        let collectsFailures: Bool

        let pickVariant: (InApp) -> MindboxFormVariant?
    }

    private func evaluate(_ query: TargetingQuery,
                          event: ApplicationEvent?,
                          completion: @escaping ([InAppTransitionData]) -> Void) {
        evaluate(query, event: event) { suitable, _ in completion(suitable) }
    }

    private func evaluate(_ query: TargetingQuery,
                          event: ApplicationEvent?,
                          completion: @escaping ([InAppTransitionData], _ cutByFetchFailure: Bool) -> Void) {
        let prepared = query.prepares()
        prepared.forEach { targetingChecker.prepare(id: $0.id, targeting: $0.targeting) }

        let candidates = query.candidates(targetingChecker.context)
        let startedAt = Date()

        let check = {
            let suitable = self.inappFilterService.filterInappsByTargeting(inapps: candidates,
                                                                           targetingChecker: self.targetingChecker,
                                                                           pickVariant: query.pickVariant)
            let cutByFetchFailure = query.collectsFailures
                ? self.collectTargetingFailures(among: candidates, suitable: suitable)
                : false

            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            Logger.common(message: """
            [InappMapper] \(query.label): \(candidates.count) candidate(s), \(suitable.count) targeted, \
            answered in \(ms) ms.
            """, level: .debug, category: .inAppMessages)

            completion(suitable, cutByFetchFailure)
        }

        if query.fetchesDependencies {
            dataFacade.fetchDependencies(model: event?.model, shouldCollectFailures: query.collectsFailures, check)
        } else {
            check()
        }
    }

    private func collectTargetingFailures(among candidates: [InApp], suitable: [InAppTransitionData]) -> Bool {
        let suitableIds = Set(suitable.map(\.inAppId))
        let failedIds = Set(candidates.map(\.id)).subtracting(suitableIds)
        let tagsByInappId: [String: [String: String]] = candidates.reduce(into: [:]) { result, inapp in
            guard failedIds.contains(inapp.id), let tags = inapp.tags else { return }
            result[inapp.id] = tags
        }
        return dataFacade.collectTargetingFailures(forFailedTargetingInappIds: failedIds, tagsByInappId: tagsByInappId)
    }

    // MARK: - Queries

    private static let overlayVariant: (InApp) -> MindboxFormVariant? = { inapp in
        inapp.form.variants.first(where: { $0.isOverlayPresentable })
    }

    private func triggerQuery(_ event: ApplicationEvent?, _ candidates: ConfigCandidates) -> TargetingQuery {
        TargetingQuery(
            label: "the trigger",
            prepares: { candidates.renderable },
            candidates: { context in
                guard let event = event else {
                    return self.inappFilterService.filterForTrigger(in: candidates)
                }

                return self.inappFilterService.filterInappsByOperationForShow(event: event,
                                                                             operationInapps: context.operationInapps,
                                                                             in: candidates)
            },
            fetchesDependencies: true,
            collectsFailures: true,
            pickVariant: Self.overlayVariant
        )
    }

    private func catchUpQuery(_ event: ApplicationEvent?, _ candidates: ConfigCandidates) -> TargetingQuery {
        TargetingQuery(
            label: "the targeting catch-up",
            prepares: { [] },
            candidates: { context in
                let listening: [InApp]
                if let event = event {
                    listening = self.inappFilterService.filterInappsByOperation(event: event,
                                                                                operationInapps: context.operationInapps,
                                                                                in: candidates)
                } else {
                    listening = candidates.renderable
                }
                let triggerable = listening.filter { $0.displayConditions != .directCall }
                return self.inappFilterService.filterOutNonOverlayInapps(triggerable)
            },
            fetchesDependencies: true,
            collectsFailures: false,
            pickVariant: Self.overlayVariant
        )
    }

    private func placeQuery(_ place: String, _ candidates: ConfigCandidates) -> TargetingQuery {
        TargetingQuery(
            label: "place '\(place)'",
            prepares: { candidates.renderable },
            candidates: { _ in self.inappFilterService.filter(place: place, in: candidates) },
            fetchesDependencies: true,
            collectsFailures: true,
            pickVariant: { $0.form.variants.first { $0.placeSystemName == place } }
        )
    }

    private func placeTargetingQuery(_ place: String, _ candidates: ConfigCandidates) -> TargetingQuery {
        TargetingQuery(
            label: "targeting at place '\(place)'",
            prepares: { [] },
            candidates: { _ in
                self.inappFilterService.inapps(addressedTo: place, in: candidates)
                    .filter { $0.displayConditions != .directCall }
            },
            fetchesDependencies: false,
            collectsFailures: false,
            pickVariant: { $0.form.variants.first { $0.placeSystemName == place } }
        )
    }

    private func pageQuery(_ ids: [String], _ candidates: ConfigCandidates) -> TargetingQuery {
        TargetingQuery(
            label: "a page asking about \(ids.count) in-app(s)",
            prepares: { candidates.renderable },
            candidates: { _ in self.inappFilterService.filter(requestedIds: ids, in: candidates) },
            fetchesDependencies: true,
            collectsFailures: false,
            pickVariant: Self.overlayVariant
        )
    }

    private func pageTargetingQuery(_ ids: [String], _ candidates: ConfigCandidates) -> TargetingQuery {
        TargetingQuery(
            label: "targeting for the page's \(ids.count) in-app(s)",
            prepares: { [] },
            candidates: { _ in self.inappFilterService.inapps(askedAbout: ids, in: candidates) },
            fetchesDependencies: false,
            collectsFailures: false,
            pickVariant: Self.overlayVariant
        )
    }

    // MARK: - After the trigger's verdict

    private func buildFirstShowable(_ inapps: [InAppTransitionData],
                                    event: ApplicationEvent?,
                                    completion: @escaping (InAppFormData?) -> Void) {
        guard !inapps.isEmpty else {
            completion(nil)
            return
        }

        var formData: InAppFormData?

        DispatchQueue.global().async {
            let operation = Self.operation(from: event)
            for inapp in inapps where formData == nil {
                formData = self.formBuilder.makeFormData(inapp, extraParams: nil, operation: operation)
            }

            DispatchQueue.main.async { [weak self] in
                if let id = formData?.inAppId {
                    self?.dataFacade.trackTargeting(id: id, tags: formData?.tags)
                    self?.$shownInappIDWithHashValue.mutate { $0[id] = Self.eventHash(event) }
                }

                completion(formData)
            }
        }
    }

    private func skipsDynamicParams(_ inapp: InAppTransitionData) -> Bool {
        guard inapp.content.dynamicParamsLoadingStrategy?.ticket != nil else { return false }

        Logger.common(message: "[InappMapper] In-app \(inapp.inAppId) loads dynamic params, which is not supported yet",
                      level: .info, category: .inAppMessages)
        return true
    }

    private struct PlacePick {
        var winner: InAppTransitionData?
        var loaded: [String: JSONValue] = [:]
        var firstFailure: EmbeddedPlaceSelection?
    }

    private func pickForPlace(from verdict: [InAppTransitionData], at place: String) -> PlacePick {
        var pick = PlacePick()

        for inapp in verdict {
            guard let strategy = inapp.content.dynamicParamsLoadingStrategy else {
                pick.winner = inapp
                break
            }
            guard let byUrl = strategy.byUrl else {
                Logger.common(message: "[InappMapper] Place '\(place)': in-app \(inapp.inAppId) loads dynamic params, which is not supported yet, skipping it",
                              level: .info, category: .inAppMessages)
                continue
            }

            switch dynamicParamsPreloader.load(byUrl) {
            case .success(let loaded):
                Logger.common(message: "[InappMapper] Place '\(place)': in-app \(inapp.inAppId) won with \(loaded.count) dynamic param(s)",
                              level: .debug, category: .inAppMessages)
                pick.winner = inapp
                pick.loaded = loaded
            case .failure(let failure):
                Logger.common(message: "[InappMapper] Place '\(place)': dynamic params of in-app \(inapp.inAppId) failed, taking the next candidate. \(failure.details)",
                              level: .info, category: .inAppMessages)
                dataFacade.reportDynamicParamsFailure(inappId: inapp.inAppId, details: failure.details, tags: inapp.tags, failureReport: .bufferedForThePass)
                pick.firstFailure = pick.firstFailure ?? .dynamicParamsFailed(inAppId: inapp.inAppId, tags: inapp.tags, failure: failure)
                continue
            }
            break
        }

        return pick
    }

    private func selection(for pick: PlacePick, cutByFetchFailure: Bool) -> EmbeddedPlaceSelection {
        if let winner = pick.winner {
            return .decided(winner, loaded: pick.loaded)
        }
        if cutByFetchFailure {
            return .targetingUnavailable
        }
        return pick.firstFailure ?? .decided(nil)
    }

    private func vouchCatchUp(_ suitable: [InAppTransitionData], event: ApplicationEvent?) {
        Logger.common(message: "[InappMapper] TR | Targeting catch-up for event \(event?.name ?? "start"): \(suitable.map(\.inAppId))",
                      level: .debug, category: .inAppMessages)

        let hash = Self.eventHash(event)
        for inapp in suitable where shownInappIDWithHashValue[inapp.inAppId] != hash {
            dataFacade.trackTargeting(id: inapp.inAppId, tags: inapp.tags)
        }
    }

    private func vouch(_ targeted: [InAppTransitionData], winner: InAppTransitionData?, at place: String) {
        for inapp in targeted {
            guard inapp.inAppId == winner?.inAppId else {
                vouchOncePerSession(for: [inapp])
                continue
            }

            guard SessionTemporaryStorage.shared.$ledger.mutate({ $0.vouchWinner(inapp.inAppId, at: place) }) else {
                Logger.common(message: "[InappMapper] In-app \(inapp.inAppId) is still what place '\(place)' vouched for last, no second Inapp.Targeting",
                              level: .debug, category: .inAppMessages)
                continue
            }

            dataFacade.trackTargeting(id: inapp.inAppId, tags: inapp.tags)
        }
    }

    private func vouchOffers(_ offered: [InAppTransitionData], by requesterInappId: String) {
        for inapp in offered {
            let offer = PageOffer(requesterInappId: requesterInappId, inappId: inapp.inAppId)
            guard SessionTemporaryStorage.shared.$ledger.mutate({ $0.vouchOffer(offer) }) else { continue }

            dataFacade.trackTargeting(id: inapp.inAppId, tags: inapp.tags)
        }
    }

    private func vouchOncePerSession(for inapps: [InAppTransitionData]) {
        for inapp in inapps {
            guard SessionTemporaryStorage.shared.$ledger.mutate({ $0.vouch(inapp.inAppId) }) else {
                Logger.common(message: "[InappMapper] In-app \(inapp.inAppId) was already vouched for in this session, no second Inapp.Targeting",
                              level: .debug, category: .inAppMessages)
                continue
            }

            self.dataFacade.trackTargeting(id: inapp.inAppId, tags: inapp.tags)
        }
    }

    private static func eventHash(_ event: ApplicationEvent?) -> Int {
        event?.hashValue ?? InAppMessageTriggerEvent.start.hashValue
    }

    private static func operation(from event: ApplicationEvent?) -> (name: String, body: String)? {
        guard let event = event else { return nil }

        let body: String
        if let model = event.model,
           let data = try? JSONEncoder().encode(model),
           let jsonString = String(data: data, encoding: .utf8) {
            body = jsonString
        } else {
            body = "{}"
        }

        return (name: event.name, body: body)
    }
}

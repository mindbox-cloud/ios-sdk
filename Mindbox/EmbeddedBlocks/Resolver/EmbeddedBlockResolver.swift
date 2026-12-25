//
//  EmbeddedBlockResolver.swift
//  Mindbox
//
//  Created by vailence on 06.08.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import MindboxLogger

struct EmbeddedBlockResolutionFailure: Equatable {

    let inAppId: String

    let tags: [String: String]?

    let reason: InAppShowFailureReason

    let details: String

    var hostReason: MindboxEmbeddedBlockFailReason?

    var isReportedByPass = false
}

enum EmbeddedBlockResolution: Equatable {

    case content(EmbeddedBlockWebContent)

    case empty

    case failure(EmbeddedBlockResolutionFailure)

    case configUnavailable

    case targetingUnavailable

    var content: EmbeddedBlockWebContent? {
        if case .content(let content) = self { return content }
        return nil
    }
}

protocol EmbeddedBlockResolving: AnyObject {

    func resolve(_ place: String,
                 trigger: ApplicationEvent?,
                 completion: @escaping (EmbeddedBlockResolution, _ processingDuration: TimeInterval, _ sessionEpoch: Int, _ configVersion: ConfigVersion?) -> Void)
}

typealias EmbeddedBlockContentLoading = (String, ApplicationEvent?, @escaping (EmbeddedBlockResolution, TimeInterval, Int, ConfigVersion?) -> Void) -> Void

final class EmbeddedBlockResolver: EmbeddedBlockResolving {

    private let load: EmbeddedBlockContentLoading

    init(load: @escaping EmbeddedBlockContentLoading = EmbeddedBlockResolver.loadFromConfig) {
        self.load = load
    }

    func resolve(_ place: String,
                 trigger: ApplicationEvent?,
                 completion: @escaping (EmbeddedBlockResolution, _ processingDuration: TimeInterval, _ sessionEpoch: Int, _ configVersion: ConfigVersion?) -> Void) {
        load(place, trigger) { resolution, processingDuration, sessionEpoch, configVersion in
            self.deliverOnMain { completion(resolution, processingDuration, sessionEpoch, configVersion) }
        }
    }

    private func deliverOnMain(_ delivery: @escaping () -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async(execute: delivery)
            return
        }

        delivery()
    }

    static func loadFromConfig(_ place: String,
                               trigger: ApplicationEvent?,
                               completion: @escaping (EmbeddedBlockResolution, TimeInterval, Int, ConfigVersion?) -> Void) {
        guard let configurationManager = DI.inject(InAppConfigurationManagerProtocol.self) else {
            Logger.common(message: "[EmbeddedBlock] No configuration manager, place '\(place)' resolves as empty",
                          level: .error, category: .embeddedBlocks)
            completion(.empty, 0, SessionTemporaryStorage.shared.ledger.sessionEpoch, nil)
            return
        }

        configurationManager.selectInappForPlace(place, trigger: trigger) { selection, processingDuration, sessionEpoch, configVersion in
            completion(resolution(from: selection, place: place), processingDuration, sessionEpoch, configVersion)
        }
    }

    static func resolution(from selection: EmbeddedPlaceSelection, place: String) -> EmbeddedBlockResolution {
        switch selection {
        case .decided(let inapp, let loaded, let warnings):
            return resolution(from: inapp, loaded: loaded, warnings: warnings, place: place)
        case .dynamicParamsFailed(let inAppId, let tags, let failure):
            Logger.common(message: "[EmbeddedBlock] Place '\(place)': dynamic params failed, failing the block",
                          level: .error, category: .embeddedBlocks)
            return .failure(EmbeddedBlockResolutionFailure(inAppId: inAppId,
                                                           tags: tags,
                                                           reason: .dynamicParamsLoadingFailed,
                                                           details: failure.details,
                                                           hostReason: failure.kind == .content ? .internalError : .networkError,
                                                           isReportedByPass: true))
        case .configUnavailable:
            return .configUnavailable
        case .targetingUnavailable:
            Logger.common(message: "[EmbeddedBlock] Place '\(place)' could not be checked: its targeting data failed to fetch — hiding the block",
                          level: .error, category: .embeddedBlocks)
            return .targetingUnavailable
        }
    }

    static func resolution(from inapp: InAppTransitionData?,
                           loaded: [String: JSONValue] = [:],
                           warnings: [InappShowWarning] = [],
                           place: String) -> EmbeddedBlockResolution {
        guard let inapp = inapp else {
            Logger.common(message: "[EmbeddedBlock] Nothing to show at place '\(place)'", category: .embeddedBlocks)
            return .empty
        }

        guard case .embedded(let embedded) = inapp.content else {
            return broken(inapp, "In-app \(inapp.inAppId) won place '\(place)' but is not an embedded block")
        }

        guard case .webview(let layer)? = embedded.content.background.layers.first else {
            return broken(inapp, "Embedded in-app \(inapp.inAppId) at place '\(place)' has no webview layer")
        }

        Logger.common(message: "[EmbeddedBlock] Place '\(place)' resolved to in-app \(inapp.inAppId)",
                      category: .embeddedBlocks)

        return .content(EmbeddedBlockWebContent(inAppId: inapp.inAppId,
                                                baseUrl: layer.baseUrl,
                                                contentUrl: layer.contentUrl,
                                                frequency: inapp.frequency,
                                                isPriority: inapp.isPriority,
                                                tags: inapp.tags,
                                                params: layer.params.merging(loaded) { _, file in file },
                                                delayTime: inapp.delayTime,
                                                warnings: warnings,
                                                logsParamsLengthOnly: inapp.content.dynamicParamsLoadingStrategy != nil))
    }

    private static func broken(_ inapp: InAppTransitionData, _ details: String) -> EmbeddedBlockResolution {
        Logger.common(message: "[EmbeddedBlock] \(details) — failing the block", level: .error, category: .embeddedBlocks)

        return .failure(EmbeddedBlockResolutionFailure(inAppId: inapp.inAppId,
                                                       tags: inapp.tags,
                                                       reason: .unknownError,
                                                       details: details))
    }
}

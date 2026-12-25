//
//  RequestedInappBuilder.swift
//  Mindbox
//
//  Created by Sergei Semko on 16.10.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import MindboxLogger

enum RequestedInappFailure: Error, Equatable {
    case notFound
    case dynamicParamsNotLoaded
}

final class RequestedInappBuilder {

    private let inappFilterService: InappFilterProtocol
    private let formBuilder: InappFormBuilder
    private let queue = DispatchQueue(label: "com.Mindbox.requestedInappBuilder.queue")
    private let loadingQueue = DispatchQueue(label: "com.Mindbox.requestedInappBuilder.loading", qos: .userInitiated, attributes: .concurrent)

    init(inappFilterService: InappFilterProtocol,
         dataFacade: InAppConfigurationDataFacadeProtocol,
         dynamicParamsPreloader: DynamicParamsPreloader = DynamicParamsPreloader()) {
        self.inappFilterService = inappFilterService
        self.formBuilder = InappFormBuilder(dataFacade: dataFacade,
                                            imageFailures: .atOnce,
                                            dynamicParamsPreloader: dynamicParamsPreloader)
    }

    func build(_ id: String,
               params: [String: JSONValue],
               from candidates: ConfigCandidates,
               _ completion: @escaping (Result<InAppFormData, RequestedInappFailure>) -> Void) {
        let sessionEpoch = SessionTemporaryStorage.shared.ledger.sessionEpoch
        queue.async { [self] in
            guard let inapp = overlayTransition(forId: id, in: candidates) else {
                DispatchQueue.main.async { completion(.failure(.notFound)) }
                return
            }

            let resolve = { [formBuilder] in
                let result = formBuilder.resolveFormData(inapp, extraParams: params, operation: nil, sessionEpoch: sessionEpoch)
                DispatchQueue.main.async { completion(result) }
            }

            if inapp.content.dynamicParamsLoadingStrategy == nil {
                resolve()
            } else {
                loadingQueue.async(execute: resolve)
            }
        }
    }

    private func overlayTransition(forId id: String, in candidates: ConfigCandidates) -> InAppTransitionData? {
        guard let inapp = inappFilterService.filter(id: id, in: candidates) else { return nil }

        guard let variant = inapp.form.variants.first(where: { $0.isOverlayPresentable }) else {
            let reason = inapp.form.variants.isEmpty
                ? "has no variant left to render"
                : "is drawn inside the host layout and cannot be shown over the screen"
            Logger.common(message: "[RequestedInappBuilder] In-app \(id) \(reason).", level: .error, category: .inAppMessages)
            return nil
        }

        return InAppTransitionData(inAppId: inapp.id,
                                   isPriority: inapp.isPriority,
                                   delayTime: inapp.delayTime,
                                   content: variant,
                                   frequency: inapp.frequency,
                                   tags: inapp.tags)
    }
}

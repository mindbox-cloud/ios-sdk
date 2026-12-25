//
//  InappFormBuilder.swift
//  Mindbox
//
//  Created by Sergei Semko on 25.08.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import UIKit
import MindboxLogger

struct InappFormBuilder {

    private let dataFacade: InAppConfigurationDataFacadeProtocol
    private let imageFailures: ImageFailureReport
    private let dynamicParamsPreloader: DynamicParamsPreloader

    init(dataFacade: InAppConfigurationDataFacadeProtocol,
         imageFailures: ImageFailureReport,
         dynamicParamsPreloader: DynamicParamsPreloader = DynamicParamsPreloader()) {
        self.dataFacade = dataFacade
        self.imageFailures = imageFailures
        self.dynamicParamsPreloader = dynamicParamsPreloader
    }

    // Blocks on image downloads and dynamic params loading: never call it on main or on a selection queue.
    func makeFormData(_ inapp: InAppTransitionData,
                      extraParams: [String: JSONValue]?,
                      operation: (name: String, body: String)?,
                      pass: InappPass? = nil) -> InAppFormData? {
        try? resolveFormData(inapp, extraParams: extraParams, operation: operation, pass: pass).get()
    }

    func resolveFormData(_ inapp: InAppTransitionData,
                         extraParams: [String: JSONValue]?,
                         operation: (name: String, body: String)?,
                         pass: InappPass? = nil,
                         sessionEpoch: Int? = nil) -> Result<InAppFormData, RequestedInappFailure> {
        Logger.common(message: "[InappFormBuilder] Starting in-app processing. [ID]: \(inapp.inAppId)", level: .debug, category: .inAppMessages)

        if case .modal(let modal) = inapp.content,
           modal.content.background.layers.contains(where: { $0.layerType == .webview }) {
            guard let strategy = inapp.content.dynamicParamsLoadingStrategy else {
                return .success(makeWebViewFormData(inapp, extraParams: extraParams, operation: operation))
            }

            var appReturnWait: TimeInterval = 0
            let preload = pass?.load(strategy, with: dynamicParamsPreloader)
                ?? dynamicParamsPreloader.load(strategy, inSession: sessionEpoch) { appReturnWait = $0 }

            switch preload {
            case .loaded(let loaded, let warnings):
                let merged = (extraParams ?? [:]).merging(loaded) { _, loaded in loaded }
                var formData = makeWebViewFormData(inapp, extraParams: merged, operation: operation, warnings: warnings)
                formData.uncountedWait = appReturnWait
                return .success(formData)
            case .sessionEnded:
                return .failure(.dynamicParamsNotLoaded)
            case .failed(let failure):
                dataFacade.reportDynamicParamsFailure(inappId: inapp.inAppId,
                                                      details: failure.details,
                                                      tags: inapp.tags,
                                                      failureReport: imageFailures)
                return .failure(.dynamicParamsNotLoaded)
            }
        }

        let urlExtractorService = DI.injectOrFail(VariantImageUrlExtractorServiceProtocol.self)
        let imageValues = urlExtractorService.extractImageURL(from: inapp.content)

        let group = DispatchGroup()
        let imageDictQueue = DispatchQueue(label: "com.mindbox.imagedict.queue", attributes: .concurrent)
        var imageDict: [String: UIImage] = [:]
        var gotError = false

        for imageValue in imageValues {
            group.enter()
            Logger.common(message: "[InappFormBuilder] Initiating the process of image loading from the URL: \(imageValue)", level: .debug, category: .inAppMessages)
            dataFacade.downloadImage(withUrl: imageValue, inappId: inapp.inAppId, tags: inapp.tags, failureReport: imageFailures) { result in
                defer {
                    group.leave()
                }

                switch result {
                case .success(let image):
                    imageDictQueue.async(flags: .barrier) {
                        imageDict[imageValue] = image
                    }
                case .failure:
                    imageDictQueue.async(flags: .barrier) {
                        gotError = true
                    }
                }
            }
        }

        group.wait()

        return imageDictQueue.sync { () -> Result<InAppFormData, RequestedInappFailure> in
            guard !imageDict.isEmpty, !gotError else { return .failure(.notFound) }

            return .success(InAppFormData(inAppId: inapp.inAppId,
                                          isPriority: inapp.isPriority,
                                          delayTime: inapp.delayTime,
                                          imagesDict: imageDict,
                                          firstImageValue: imageValues.first ?? "",
                                          content: inapp.content,
                                          frequency: inapp.frequency,
                                          tags: inapp.tags,
                                          operation: operation,
                                          extraParams: extraParams))
        }
    }

    private func makeWebViewFormData(_ inapp: InAppTransitionData,
                                     extraParams: [String: JSONValue]?,
                                     operation: (name: String, body: String)?,
                                     warnings: [InappShowWarning] = []) -> InAppFormData {
        InAppFormData(inAppId: inapp.inAppId,
                      isPriority: inapp.isPriority,
                      delayTime: inapp.delayTime,
                      imagesDict: [:],
                      firstImageValue: "",
                      content: inapp.content,
                      frequency: inapp.frequency,
                      tags: inapp.tags,
                      operation: operation,
                      extraParams: extraParams,
                      warnings: warnings)
    }
}

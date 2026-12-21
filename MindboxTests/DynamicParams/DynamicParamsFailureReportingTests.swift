//
//  DynamicParamsFailureReportingTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 18.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Dynamic params failure reporting")
struct DynamicParamsFailureReportingTests {

    private let failureManager = MockInappShowFailureManager()
    private let facade: InAppConfigurationDataFacade

    init() {
        TestConfiguration.configure()
        facade = InAppConfigurationDataFacade(segmentationService: MockSegmentationService(),
                                              targetingChecker: DI.injectOrFail(InAppTargetingCheckerProtocol.self),
                                              imageService: DI.injectOrFail(ImageDownloadServiceProtocol.self),
                                              tracker: DI.injectOrFail(InAppMessagesTracker.self),
                                              failureManager: failureManager)
    }

    @Test("In a normal pass the failure is buffered with the reason and details")
    func bufferedForThePass() {
        facade.reportDynamicParamsFailure(inappId: "a", details: "boom, url: https://x.test/f.json", tags: ["k": "v"],
                                          failureReport: .bufferedForThePass)

        #expect(failureManager.failures.count == 1)
        #expect(failureManager.failures.first?.inappId == "a")
        #expect(failureManager.failures.first?.reason == .dynamicParamsLoadingFailed)
        #expect(failureManager.failures.first?.details == "boom, url: https://x.test/f.json")
        #expect(failureManager.failures.first?.tags == ["k": "v"])
        #expect(failureManager.sentAtOnce.isEmpty)
    }

    @Test("For show by id the failure is sent at once")
    func sentAtOnce() {
        facade.reportDynamicParamsFailure(inappId: "b", details: "boom", tags: nil, failureReport: .atOnce)

        #expect(failureManager.sentAtOnce.map(\.inappId) == ["b"])
        #expect(failureManager.sentAtOnce.map(\.reason) == [.dynamicParamsLoadingFailed])
        #expect(failureManager.failures.isEmpty)
    }

    @Test("The reason is dynamic_params_loading_failed")
    func reasonRawValue() {
        #expect(InAppShowFailureReason.dynamicParamsLoadingFailed.rawValue == "dynamic_params_loading_failed")
    }
}

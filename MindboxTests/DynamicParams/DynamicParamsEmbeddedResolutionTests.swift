//
//  DynamicParamsEmbeddedResolutionTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 21.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
import UIKit
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params in the embedded block resolution")
struct DynamicParamsEmbeddedResolutionTests {

    private static let byUrl = DynamicParamsLoadingStrategy.byUrl(.init(url: URL(string: "https://example.com/p.json")!,
                                                                          params: ["html": "html"]))

    private static func inapp(strategy: DynamicParamsLoadingStrategy?) -> InAppTransitionData {
        let layer = WebviewContentBackgroundLayer(baseUrl: "https://inapp.local/popup",
                                                  contentUrl: "https://mindbox.ru/c.html",
                                                  params: ["a": .string("layer"), "keep": .string("layer")],
                                                  dynamicParamsLoadingStrategy: strategy)
        let content = InappFormVariantContent(background: ContentBackground(layers: [.webview(layer)]), elements: nil)
        let variant = MindboxFormVariant.embedded(EmbeddedFormVariant(content: content, placeSystemName: "place"))
        return InAppTransitionData(inAppId: "block-1", isPriority: false, delayTime: nil, content: variant, frequency: nil, tags: nil)
    }

    @Test("File values are merged over the layer params, the file wins on a clash")
    func fileOverridesLayerParams() throws {
        let inapp = Self.inapp(strategy: Self.byUrl)

        let resolution = EmbeddedBlockResolver.resolution(from: .decided(inapp, loaded: ["a": .string("file"), "extra": .string("x")]),
                                                          place: "place")

        let content = try #require(resolution.content)
        #expect(content.params == ["a": .string("file"), "keep": .string("layer"), "extra": .string("x")])
    }

    @Test("Content from a by-url in-app logs params by length only")
    func byUrlContentLogsLengthOnly() {
        let resolution = EmbeddedBlockResolver.resolution(from: .decided(Self.inapp(strategy: Self.byUrl), loaded: ["a": .string("f")]),
                                                          place: "place")

        #expect(resolution.content?.logsParamsLengthOnly == true)
    }

    @Test("Content from a by-operation in-app logs params by length only")
    func byOperationContentLogsLengthOnly() {
        let inapp = Self.inapp(strategy: .byOperation(ByOperationStub.strategy()))
        let resolution = EmbeddedBlockResolver.resolution(from: .decided(inapp, loaded: ["a": .string("personal")]), place: "place")

        #expect(resolution.content?.logsParamsLengthOnly == true)
    }

    @Test("Content from an in-app without a strategy logs as before and keeps the layer params")
    func plainContentLogsAsBefore() throws {
        let resolution = EmbeddedBlockResolver.resolution(from: .decided(Self.inapp(strategy: nil)), place: "place")

        let content = try #require(resolution.content)
        #expect(content.logsParamsLengthOnly == false)
        #expect(content.params == ["a": .string("layer"), "keep": .string("layer")])
    }

    @Test("A dynamic params failure becomes a failure resolution with the first candidate's data")
    func failureResolution() {
        let resolution = EmbeddedBlockResolver.resolution(from: .dynamicParamsFailed(inAppId: "first", tags: ["t": "v"], failure: DynamicParamsLoadFailure(kind: .content, details: "file is not a JSON object")),
                                                          place: "place")

        guard case .failure(let failure) = resolution else { Issue.record("not a failure: \(resolution)"); return }
        #expect(failure.inAppId == "first")
        #expect(failure.tags == ["t": "v"])
        #expect(failure.reason == .dynamicParamsLoadingFailed)
        #expect(failure.details.contains("file is not a JSON object"))
        #expect(failure.isReportedByPass)
    }

    @Test("Only a dynamic params failure is marked as reported by the pass")
    func otherFailuresAreNotReportedByPass() {
        let resolution = EmbeddedBlockResolver.resolution(from: .decided(InAppTransitionData(inAppId: "modal", isPriority: false, delayTime: nil,
                                                                                           content: .unknown, frequency: nil, tags: nil)),
                                                          place: "place")

        guard case .failure(let failure) = resolution else { Issue.record("not a failure: \(resolution)"); return }
        #expect(!failure.isReportedByPass)
    }

    @Test("The kind of the load failure picks the host reason, the analytics reason and details stay",
          arguments: [(DynamicParamsLoadFailure.Kind.content, MindboxEmbeddedBlockFailReason.internalError),
                      (.network, .networkError)])
    func kindPicksHostReason(kind: DynamicParamsLoadFailure.Kind, hostReason: MindboxEmbeddedBlockFailReason) {
        let resolution = EmbeddedBlockResolver.resolution(from: .dynamicParamsFailed(inAppId: "first", tags: nil, failure: DynamicParamsLoadFailure(kind: kind, details: "d, url: u")),
                                                          place: "place")

        guard case .failure(let failure) = resolution else { Issue.record("not a failure: \(resolution)"); return }
        #expect(failure.hostReason == hostReason)
        #expect(failure.reason == .dynamicParamsLoadingFailed)
        #expect(failure.details == "d, url: u")
        #expect(resolution.collapse?.state == .failed(hostReason))
    }

    @Test("A failure with its own host reason collapses with it, not with the mapped one")
    func hostReasonWinsOverMapping() {
        let resolution = EmbeddedBlockResolution.failure(.init(inAppId: "block", tags: nil, reason: .webviewLoadFailed,
                                                               details: "d", hostReason: .internalError))

        #expect(resolution.collapse?.state == .failed(.internalError))
    }

    @Test("A failure without a host reason collapses with the mapped one",
          arguments: [(InAppShowFailureReason.webviewLoadFailed, MindboxEmbeddedBlockFailReason.networkError),
                      (.dynamicParamsLoadingFailed, .networkError)])
    func mappedReasonWithoutHostReason(reason: InAppShowFailureReason, expected: MindboxEmbeddedBlockFailReason) {
        let resolution = EmbeddedBlockResolution.failure(.init(inAppId: "block", tags: nil, reason: reason, details: "d"))

        #expect(resolution.collapse?.state == .failed(expected))
    }

    @Test("The failure ends the block as failed with networkError, which is what onFail gets")
    func failureCollapsesToNetworkError() {
        let resolution = EmbeddedBlockResolver.resolution(from: .dynamicParamsFailed(inAppId: "first", tags: nil, failure: DynamicParamsLoadFailure(kind: .network, details: "d")),
                                                          place: "place")

        guard case .failed(let reason)? = resolution.collapse?.state else { Issue.record("not failed"); return }
        #expect(reason == .networkError)
    }

    @Test("dynamicParamsLoadingFailed maps to networkError")
    func reasonMapping() {
        #expect(MindboxEmbeddedBlockFailReason(.dynamicParamsLoadingFailed) == .networkError)
    }

    @Test("Content differing only in the length-only log flag is a different page")
    func logFlagChangeMakesANewPage() {
        func content(lengthOnly: Bool) -> EmbeddedBlockWebContent {
            EmbeddedBlockWebContent(inAppId: "block", baseUrl: "https://inapp.local/b", contentUrl: "https://mindbox.ru/b.html",
                                    frequency: .unlimited, tags: nil, params: ["a": .string("1")], logsParamsLengthOnly: lengthOnly)
        }

        #expect(!content(lengthOnly: true).isSamePage(as: content(lengthOnly: false)))
        #expect(content(lengthOnly: true).isSamePage(as: content(lengthOnly: true)))
    }

    @Test("An empty place is still empty")
    func emptyStaysEmpty() {
        #expect(EmbeddedBlockResolver.resolution(from: .decided(nil), place: "place") == .empty)
    }

    @Test("Targeting unavailable stays what the selection said")
    func targetingUnavailableStays() {
        #expect(EmbeddedBlockResolver.resolution(from: .targetingUnavailable, place: "place") == .targetingUnavailable)
    }
}

@MainActor
@Suite("The block page log of a by-url in-app")
final class DynamicParamsBlockPageLogTests {

    private let facade = ReadyLogFacadeSpy()

    private func makePage(lengthOnly: Bool) -> EmbeddedBlockWebViewPage {
        TestConfiguration.configure()
        let content = EmbeddedBlockWebContent(inAppId: "block", baseUrl: "https://inapp.local/b", contentUrl: "https://mindbox.ru/b.html",
                                              frequency: .unlimited, tags: nil, params: [:], logsParamsLengthOnly: lengthOnly)
        return EmbeddedBlockWebViewPage(content: content,
                                        facade: facade,
                                        registry: MindboxWebPageRegistry(),
                                        actionRegistry: WebBridgeActionRegistry(handlers: []),
                                        noCacheRetryPolicy: WebViewNoCacheRetryPolicy { true })
    }

    @Test("The page tells its web layer to log payloads by length only for a by-url in-app")
    func facadeFlagFollowsContent() {
        _ = makePage(lengthOnly: true)

        #expect(facade.logsParamsLengthOnly)
    }

    @Test("The ready answer of a by-url block is logged with the payload length only")
    func readyAnswerLogsLengthOnly() {
        let page = makePage(lengthOnly: true)

        page.send(BridgeMessage(type: .response, action: .ready, payload: .string("{}")))

        #expect(facade.sent.map(\.logsPayloadLengthOnly) == [true])
    }

    @Test("Other messages of a by-url block are logged as before")
    func otherMessagesAreUntouched() {
        let page = makePage(lengthOnly: true)

        page.send(BridgeMessage(type: .request, action: .ready, payload: .string("{}")))
        page.send(BridgeMessage(type: .response, action: .syncOperation, payload: .string("{}")))

        #expect(facade.sent.map(\.logsPayloadLengthOnly) == [false, false])
    }

    @Test("A block without a by-url strategy logs the ready answer as before")
    func plainBlockIsUntouched() {
        facade.logsParamsLengthOnly = true
        let page = makePage(lengthOnly: false)

        page.send(BridgeMessage(type: .response, action: .ready, payload: .string("{}")))

        #expect(!facade.logsParamsLengthOnly)
        #expect(facade.sent.map(\.logsPayloadLengthOnly) == [false])
    }
}

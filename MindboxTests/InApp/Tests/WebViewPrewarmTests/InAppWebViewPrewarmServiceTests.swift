//
//  InAppWebViewPrewarmServiceTests.swift
//  MindboxTests
//
//  Created by Sergei Semko on 06.07.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
import WebKit
@_spi(Internal) @testable import Mindbox

@MainActor
@Suite("InApp WebView prewarm service guards", .tags(.webView))
struct InAppWebViewPrewarmServiceTests {

    private final class SpyWebView: WKWebView {
        private(set) var loadedHTMLCount = 0
        private(set) var loadedBaseURLs: [URL?] = []
        private(set) var loadedWithNavigationDelegate: [Bool] = []
        private(set) var stopLoadingCount = 0
        private(set) var evaluatedScriptCount = 0
        var stubbedIsLoading = false

        override var isLoading: Bool { stubbedIsLoading }

        override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? {
            loadedHTMLCount += 1
            loadedBaseURLs.append(baseURL)
            loadedWithNavigationDelegate.append(navigationDelegate != nil)
            return nil
        }

        override func stopLoading() {
            stopLoadingCount += 1
        }

        override func evaluateJavaScript(_ javaScriptString: String,
                                         completionHandler: (@MainActor (Any?, (any Error)?) -> Void)? = nil) {
            evaluatedScriptCount += 1
        }
    }

    private let spy: SpyWebView
    private let service: InAppWebViewPrewarmService

    init() throws {
        self = try Self.init(cachedConfig: nil)
    }

    private init(cachedConfig: ConfigResponse?) throws {
        let spy = SpyWebView(frame: .zero, configuration: WKWebViewConfiguration())
        self.spy = spy

        let storage = MockPersistenceStorage()
        storage.configuration = try MBConfiguration(endpoint: "Test.Endpoint", domain: "api.mindbox.ru")
        storage.deviceUUID = "test-device-uuid"

        service = InAppWebViewPrewarmService(
            persistenceStorage: storage,
            makeWebView: { spy },
            fetchHTML: { _, completion in completion("<html><body>content</body></html>") },
            loadCachedConfig: { cachedConfig }
        )
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func waitUntil(_ condition: @autoclosure () -> Bool,
                           sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let isMet = await pollUntil(value: condition, condition: { $0 })
        try #require(isMet, "gave up after 30 s", sourceLocation: sourceLocation)
    }

    // FIXME: Another service only shows that there was time enough. Let InAppWebViewPrewarmService.init take the queue
    // prewarmProcess() starts on, now DispatchQueue.global(qos: .utility), then wait here for a block put on it.
    private func waitForTheHeadStartOfAnotherService() async throws {
        let other = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        other.service.prewarmProcess()
        try await other.waitUntil(other.spy.loadedHTMLCount == 2)
    }

    @Test("Without a cached webview config nothing is created at init")
    func initWithoutCachedConfigCreatesNothing() async {
        service.prewarmProcess()
        service.prewarmProcess()
        await drainMainQueue()
        await drainMainQueue()

        #expect(spy.loadedHTMLCount == 0)
        #expect(service.borrowWarmWebView() == nil)
    }

    @Test("A cached config with webview in-apps starts the resource prewarm at init")
    func headStartRunsFromCachedConfig() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))

        suite.service.prewarmProcess()

        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)
    }

    @Test("Resource prewarm runs once: preconnect page, then the content page with the prewarm params")
    func resourcePrewarmRunsOnce() async throws {
        let config = try loadPrewarmTestConfig("InAppWebviewValid")
        service.prewarmResources(for: config)
        service.prewarmResources(for: config)
        await drainMainQueue()
        await drainMainQueue()

        #expect(spy.loadedHTMLCount == 2)

        let contentBaseURL = try #require(spy.loadedBaseURLs.last ?? nil)
        #expect(contentBaseURL.host == "inapp.local")
        let query = try #require(URLComponents(url: contentBaseURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(URLQueryItem(name: "prewarm", value: "1")))
        #expect(query.contains(URLQueryItem(name: "endpointId", value: "Test.Endpoint")))
        #expect(query.contains(URLQueryItem(name: "deviceUuid", value: "test-device-uuid")))

        let scriptsThatWouldLeakIntoABorrowedShow = spy.configuration.userContentController.userScripts
        #expect(scriptsThatWouldLeakIntoABorrowedShow.isEmpty)
    }

    @Test("The prewarm instance is pinned by the navigation policy until a show takes over")
    func prewarmArmsNavigationPolicy() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)

        #expect(suite.spy.navigationDelegate is InAppWebViewPrewarmNavigationPolicy)
    }

    @Test("Borrow stops in-flight loading, tears the prewarm page down, and keeps the instance")
    func borrowStopsLoadingAndKeepsInstance() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)

        let borrowed = suite.service.borrowWarmWebView()

        #expect(borrowed === suite.spy)
        #expect(suite.spy.stopLoadingCount == 1)
        #expect(suite.spy.loadedHTMLCount == 3)

        #expect(suite.service.borrowWarmWebView() == nil)

        suite.service.parkWarmWebView()
        await suite.drainMainQueue()
        #expect(suite.service.borrowWarmWebView() === suite.spy)
    }

    @Test("Borrow refuses an instance whose prewarm navigation hasn't settled and parks it for the next show")
    func borrowRefusesMidNavigationInstance() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)
        suite.spy.stubbedIsLoading = true

        #expect(suite.service.borrowWarmWebView() == nil)
        #expect(suite.spy.stopLoadingCount == 1)
        #expect(suite.spy.loadedHTMLCount == 3)

        suite.spy.stubbedIsLoading = false
        #expect(suite.service.borrowWarmWebView() === suite.spy)
    }

    @Test("Our own blank page in flight does not refuse the next borrow")
    func borrowAcceptsAnInstanceSettlingToOurOwnBlankPage() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)

        _ = suite.service.borrowWarmWebView()
        suite.service.parkWarmWebView()
        await suite.drainMainQueue()
        suite.spy.stubbedIsLoading = true

        #expect(suite.service.borrowWarmWebView() === suite.spy)
    }

    @Test("Resource prewarm never navigates a borrowed instance")
    func resourcePrewarmSkippedAfterBorrow() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)
        _ = suite.service.borrowWarmWebView()

        suite.service.prewarmResources(for: try loadPrewarmTestConfig("InAppWebviewValid"))
        await suite.drainMainQueue()
        await suite.drainMainQueue()

        #expect(suite.spy.loadedHTMLCount == 3)
    }

    @Test("A show starting before any prewarm blocks later resource prewarms")
    func showBeforePrewarmBlocksLaterPrewarm() async throws {
        #expect(service.borrowWarmWebView() == nil)

        service.prewarmResources(for: try loadPrewarmTestConfig("InAppWebviewValid"))
        await drainMainQueue()
        await drainMainQueue()

        #expect(spy.loadedHTMLCount == 0)
    }

    @Test("A config without webview in-apps releases the unused warm instance")
    func noWebviewConfigReleasesInstance() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)

        suite.service.prewarmResources(for: ConfigResponse())
        await suite.drainMainQueue()

        #expect(suite.spy.stopLoadingCount == 1)
        #expect(suite.service.borrowWarmWebView() == nil)
    }

    @Test("Parking an idle borrowed instance loads a blank page to stop hidden JS")
    func parkingLoadsBlankPage() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)
        _ = suite.service.borrowWarmWebView()

        suite.service.parkWarmWebView()
        await suite.drainMainQueue()

        #expect(suite.spy.loadedHTMLCount == 4)
    }

    @Test("An off-main borrow is refused without touching the warm instance")
    func offMainBorrowRefusedSafely() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)

        nonisolated(unsafe) let service = suite.service
        let refused = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global().async {
                continuation.resume(returning: service.borrowWarmWebView() == nil)
            }
        }

        #expect(refused)
        #expect(suite.service.borrowWarmWebView() === suite.spy)
    }

    @Test("A memory warning frees the parked instance; the disk cache keeps the prewarm benefit")
    func memoryWarningFreesParkedInstance() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await suite.drainMainQueue()

        #expect(suite.spy.stopLoadingCount == 1)
        #expect(suite.service.borrowWarmWebView() == nil)
    }

    @Test("A memory warning never touches an instance lent to a live show")
    func memoryWarningSparesLentInstance() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)
        _ = suite.service.borrowWarmWebView()

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await suite.drainMainQueue()

        suite.service.parkWarmWebView()
        await suite.drainMainQueue()
        #expect(suite.service.borrowWarmWebView() === suite.spy)
    }

    @Test("A page that ends hands its warm instance back in the same turn, and the next page borrows it at once")
    func endedPageHandsTheWarmInstanceToTheNextPageInTheSameTurn() async throws {
        let suite = try await Self.prewarmed()
        let first = suite.makePage()
        #expect(first.makeView() === suite.spy)

        first.endShow()
        let second = suite.makePage()

        #expect(second.makeView() === suite.spy)
    }

    @Test("A page that ends gives its instance back with its bridge taken off before the blank page loads")
    func endedPageLoadsTheBlankPageWithoutItsBridgeAsDelegate() async throws {
        let suite = try await Self.prewarmed()
        let page = suite.makePage()
        #expect(suite.spy.navigationDelegate != nil)

        page.endShow()

        #expect(suite.spy.navigationDelegate == nil)
        #expect(suite.spy.loadedWithNavigationDelegate.last == false)
    }

    @Test("A late cleanup from an ended page leaves the instance the next page took alone")
    func lateCleanupFromAnEndedPageLeavesTheNextPagesInstanceAlone() async throws {
        let suite = try await Self.prewarmed()
        let first = suite.makePage()
        first.endShow()
        _ = suite.makePage()
        let stopsByTheNextPage = suite.spy.stopLoadingCount

        first.cleanWebView()
        await suite.drainMainQueue()

        #expect(suite.spy.stopLoadingCount == stopsByTheNextPage)
    }

    @Test("An ended page runs no script on the instance it gave back")
    func endedPageRunsNoScript() async throws {
        let suite = try await Self.prewarmed()
        let first = suite.makePage()
        first.endShow()
        var failed = false

        first.evaluateJavaScript("1") { result in
            if case .failure = result { failed = true }
        }

        #expect(failed)
    }

    @Test("A script asked on main reaches the page in the same turn, before the page can end and give its instance away")
    func scriptAskedOnMainReachesThePageInTheSameTurn() async throws {
        let suite = try await Self.prewarmed()
        let page = suite.makePage()

        page.evaluateJavaScript("1") { _ in }
        page.endShow()

        #expect(suite.spy.evaluatedScriptCount == 1)
    }

    @Test("An ended page sends its page no message through the instance it gave back")
    func endedPageSendsNoMessage() async throws {
        let suite = try await Self.prewarmed()
        let first = suite.makePage()
        first.endShow()

        first.sendToJS(BridgeMessage(type: .request, action: .localStateChanged, payload: .object([:])))

        #expect(suite.spy.evaluatedScriptCount == 0)
    }

    @Test("A late park from a show that already gave its instance back loads no second blank page")
    func lateParkAfterAReturnLoadsNothing() async throws {
        let suite = try await Self.prewarmed()
        let borrowed = try #require(suite.service.borrowWarmWebView())
        suite.service.returnWarmWebView(borrowed)
        let loadsAfterTheReturn = suite.spy.loadedHTMLCount

        suite.service.parkWarmWebView()
        await suite.drainMainQueue()

        #expect(suite.spy.loadedHTMLCount == loadsAfterTheReturn)
    }

    @Test("A late park from a show that gave its instance back leaves it alone once a newer show holds it")
    func lateParkLeavesTheNewerShowsInstanceAlone() async throws {
        let suite = try await Self.prewarmed()
        let borrowed = try #require(suite.service.borrowWarmWebView())
        suite.service.returnWarmWebView(borrowed)
        let reborrowed = try #require(suite.service.borrowWarmWebView())
        let newerPage = UIView()
        newerPage.addSubview(reborrowed)
        let loadsByTheNewerShow = suite.spy.loadedHTMLCount

        suite.service.parkWarmWebView()
        await suite.drainMainQueue()

        #expect(suite.spy.loadedHTMLCount == loadsByTheNewerShow)
        #expect(suite.service.borrowWarmWebView() == nil)
        withExtendedLifetime(newerPage) {}
    }

    @Test("Only the instance lent out can be returned")
    func onlyTheLentInstanceCanBeReturned() async throws {
        let suite = try await Self.prewarmed()
        suite.service.returnWarmWebView(suite.spy)
        #expect(suite.spy.loadedHTMLCount == 2)

        _ = suite.service.borrowWarmWebView()
        suite.service.returnWarmWebView(WKWebView())

        #expect(suite.service.borrowWarmWebView() == nil)
    }

    private static func prewarmed() async throws -> Self {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))
        suite.service.prewarmProcess()
        try await suite.waitUntil(suite.spy.loadedHTMLCount == 2)
        return suite
    }

    private func makePage() -> MindboxWebViewFacade {
        MindboxWebViewFacade(params: nil,
                             operation: nil,
                             userAgent: SDKUserAgent.build(),
                             inAppId: "inapp-1",
                             prewarmService: service,
                             log: { _ in },
                             logError: { _ in })
    }

    @Test("Observed hosts are persisted under the configuration endpoint")
    func rememberObservedHostsPersistsUnderEndpoint() throws {
        let storage = MockPersistenceStorage()
        storage.configuration = try MBConfiguration(endpoint: "Test.Endpoint", domain: "api.mindbox.ru")
        let service = InAppWebViewPrewarmService(
            persistenceStorage: storage,
            makeWebView: { SpyWebView(frame: .zero, configuration: WKWebViewConfiguration()) },
            fetchHTML: { _, completion in completion(nil) },
            loadCachedConfig: { nil }
        )

        service.rememberObservedHosts(["a.example", "b.example"])

        #expect(storage.webViewLearnedHosts?["Test.Endpoint"] == ["a.example", "b.example"])
    }

    @Test("A content-page fetch failure degrades to preconnect-only")
    func contentFetchFailureLeavesPreconnectOnly() async throws {
        let storage = MockPersistenceStorage()
        storage.configuration = try MBConfiguration(endpoint: "Test.Endpoint", domain: "api.mindbox.ru")
        let spy = SpyWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let service = InAppWebViewPrewarmService(
            persistenceStorage: storage,
            makeWebView: { spy },
            fetchHTML: { _, completion in completion(nil) },
            loadCachedConfig: { nil }
        )

        service.prewarmResources(for: try loadPrewarmTestConfig("InAppWebviewValid"))
        await drainMainQueue()
        await drainMainQueue()

        #expect(spy.loadedHTMLCount == 1)
    }

    // MARK: Feature toggle

    private static func config(prewarmToggle: Bool?) throws -> ConfigResponse {
        let base = try loadPrewarmTestConfig("InAppWebviewValid")
        let toggles = Settings.FeatureToggles(
            shouldSendInAppShowError: nil,
            shouldSendInAppTags: nil,
            shouldPrewarmInAppWebView: prewarmToggle,
            shouldCacheInAppWebView: nil
        )
        let settings = Settings(
            operations: nil, ttl: nil, slidingExpiration: nil,
            inapp: nil, featureToggles: toggles, baseAddresses: nil
        )
        return ConfigResponse(inapps: base.inapps, settings: settings)
    }

    @Test("Prewarm toggle off in the cached config skips the head start")
    func prewarmToggleOffSkipsHeadStart() async throws {
        let suite = try Self.init(cachedConfig: Self.config(prewarmToggle: false))

        suite.service.prewarmProcess()
        try await waitForTheHeadStartOfAnotherService()
        await suite.drainMainQueue()

        #expect(suite.spy.loadedHTMLCount == 0)
        #expect(suite.service.borrowWarmWebView() == nil)
    }

    @Test("Prewarm toggle off in the fresh config releases the stage-1 instance")
    func prewarmToggleOffReleasesStageOneInstance() async throws {
        service.prewarmResources(for: try loadPrewarmTestConfig("InAppWebviewValid"))
        await drainMainQueue()
        #expect(spy.loadedHTMLCount == 2)

        service.prewarmResources(for: try Self.config(prewarmToggle: false))
        await drainMainQueue()

        #expect(spy.stopLoadingCount >= 1)
        #expect(service.borrowWarmWebView() == nil)
    }

    @Test("A present section without the key, or an explicit true, keeps the prewarm on",
          arguments: [nil, true] as [Bool?])
    func prewarmToggleAbsentOrTrueKeepsFeatureOn(_ toggle: Bool?) async throws {
        service.prewarmResources(for: try Self.config(prewarmToggle: toggle))
        await drainMainQueue()

        #expect(spy.loadedHTMLCount == 2)
    }

    @Test("A toggle-off release that beats the slow stage-1 hop still kills the head start")
    func releaseBeforeStageOneBlocksHeadStart() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))

        suite.service.prewarmResources(for: try Self.config(prewarmToggle: false))
        await suite.drainMainQueue()

        suite.service.prewarmProcess()
        try await waitForTheHeadStartOfAnotherService()
        await suite.drainMainQueue()

        #expect(suite.spy.loadedHTMLCount == 0)
        #expect(suite.service.borrowWarmWebView() == nil)
    }

    @Test("A no-layers release also blocks a late stage-1 hop")
    func noLayersReleaseBlocksLateStageOne() async throws {
        let suite = try Self.init(cachedConfig: loadPrewarmTestConfig("InAppWebviewValid"))

        suite.service.prewarmResources(for: ConfigResponse())
        await suite.drainMainQueue()

        suite.service.prewarmProcess()
        try await waitForTheHeadStartOfAnotherService()
        await suite.drainMainQueue()

        #expect(suite.spy.loadedHTMLCount == 0)
    }
}

@Suite("InApp WebView prewarm navigation policy", .tags(.webView))
@MainActor
struct InAppWebViewPrewarmNavigationPolicyTests {

    private let policy = InAppWebViewPrewarmNavigationPolicy()

    @Test("SDK-issued documents are allowed; anything else on the main frame is cancelled")
    func pinsMainFrameToIssuedDocuments() throws {
        let issued = try #require(URL(string: "https://inapp.local/popup?prewarm=1"))
        policy.allow(issued)

        #expect(policy.decision(for: issued, targetIsMainFrame: true) == .allow)
        #expect(policy.decision(for: URL(string: "https://evil.example/landing"), targetIsMainFrame: true) == .cancel)
        #expect(policy.decision(for: URL(string: "about:blank"), targetIsMainFrame: true) == .allow)
    }

    @Test("Subframes stay the page's own business; a nil target frame (window.open) is pinned")
    func subframesAllowedNilTargetPinned() {
        #expect(policy.decision(for: URL(string: "https://ads.example/frame"), targetIsMainFrame: false) == .allow)
        #expect(policy.decision(for: URL(string: "https://popup.example/win"), targetIsMainFrame: nil) == .cancel)
    }
}

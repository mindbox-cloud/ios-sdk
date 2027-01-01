//
//  EmbeddedBlockReleaseTests.swift
//  MindboxTests
//
//  Created by vailence on 14.10.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import SwiftUI
import UIKit
import WebKit
@_spi(Internal) @testable import Mindbox

@Suite("Embedded block release, real web chain", .tags(.embeddedBlocks), .serialized)
@MainActor
struct EmbeddedBlockReleaseTests {

    @Test("A block let go while its page is still loading is released whole")
    func blockLetGoMidLoadIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            block.attach()
            await block.waitUntilThePageStartsLoading()
        }

        chain.expectReleased()
    }

    @Test("A block let go after its page rendered is released whole")
    func blockLetGoAfterReadyIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            block.attach()
            await block.waitUntilLoaded()
            #expect(chain.pagesInRegistry == 1, "a booted page joins the registry")
        }

        chain.expectReleased()
    }

    @Test("A block let go after a reload is released, the dropped page with it")
    func blockLetGoAfterReloadIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            block.attach()
            await block.waitUntilLoaded()
            block.reload()
            await block.waitUntilThePageStartsLoading()
        }

        chain.expectReleased()
        #expect(chain.pagesBuilt == 2)
    }

    @Test("A block whose page stayed silent until the timeout is released whole")
    func blockTimedOutIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            block.attach()
            await block.waitUntilThePageHasLoaded()
            block.waitBudget.scheduler.fireAll()
            await block.waitForAnOutcome()
            #expect(block.outcomes.events == [.failed(.internalError)])
        }

        chain.expectReleased()
    }

    @Test("A block dismantled by SwiftUI is released whole")
    func blockDismantledBySwiftUIIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            let coordinator = EmbeddedBlockRepresentable.Coordinator(appearance: .constant(nil),
                                                                     onLoad: nil, onEmpty: nil, onFail: nil)
            block.view.delegate = coordinator
            EmbeddedBlockRepresentable.observe(block.view, with: coordinator)
            block.attach()
            await block.waitUntilThePageHasLoaded()
            EmbeddedBlockRepresentable.dismantleUIView(block.view, coordinator: coordinator)
        }

        chain.expectReleased()
    }

    @Test("A block reloaded many times in a row is released, every dropped page with it")
    func blockReloadedInAStormIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            block.attach()
            await block.waitUntilLoaded()
            for _ in 0..<10 {
                block.reload()
                await block.waitUntilThePageStartsLoading()
            }
        }

        chain.expectReleased()
        #expect(chain.pagesBuilt == 11)
    }

    @Test("A block let go with a data push still unconfirmed is released whole")
    func blockLetGoDuringADataPushIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            block.attach()
            await block.waitUntilLoaded()
            await block.waitUntilThePageHasLoaded()
            chain.pushNewData()
            await block.waitUntilThePageReceives("initDataUpdated")
            #expect(block.provider.isAwaitingDataPushConfirmation, "the page was told and owes a confirmation")
        }

        chain.expectReleased()
        #expect(chain.pagesBuilt == 1)
    }

    @Test("A block that went to the background and came back is released whole")
    func blockAfterBackgroundRoundTripIsReleased() async {
        let chain = Chain()

        await chain.exercise { block in
            block.attach()
            await block.waitUntilLoaded()
            chain.presenceBed.enterBackground()
            await drainMainQueue(until: { false })
            chain.presenceBed.returnToApp()
            chain.presenceBed.finishSessionCheck()
            await drainMainQueue(until: { false })
        }

        chain.expectReleased()
    }

    @Test("Blocks created and dropped in a row leave nothing behind")
    func repeatedBlocksLeaveNothingBehind() async {
        let chain = Chain()

        for _ in 0..<5 where chain.isReleased {
            await chain.exercise { block in
                block.attach()
                await block.waitUntilThePageStartsLoading()
            }
        }

        chain.expectReleased()
        #expect(chain.pagesBuilt == 5)
    }
}

// MARK: - The chain

@MainActor
private final class Chain {

    private struct HeldBlock {
        weak var view: MindboxEmbeddedBlockView?
        weak var provider: EmbeddedBlockWebViewProvider?
    }

    private struct HeldPage {
        weak var page: EmbeddedBlockWebViewPage?
        weak var facade: MindboxWebViewFacade?
        weak var webView: WKWebView?
        weak var bridge: MindboxWebBridge?

        init(_ page: EmbeddedBlockWebViewPage) {
            self.page = page
            let facade = page.facade as? MindboxWebViewFacade
            self.facade = facade
            webView = facade?.makeView() as? WKWebView
            bridge = facade?.bridge
        }

        var isReleased: Bool { page == nil && facade == nil && webView == nil && bridge == nil }
    }

    @MainActor
    final class Block {
        let view: MindboxEmbeddedBlockView
        let provider: EmbeddedBlockWebViewProvider
        let outcomes = EmbeddedBlockViewDelegateMock()
        let waitBudget: EmbeddedBlockWaitBudgetBed
        private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        private let latestPage: () -> EmbeddedBlockWebViewPage?

        init(view: MindboxEmbeddedBlockView,
             provider: EmbeddedBlockWebViewProvider,
             waitBudget: EmbeddedBlockWaitBudgetBed,
             latestPage: @escaping () -> EmbeddedBlockWebViewPage?) {
            self.view = view
            self.provider = provider
            self.waitBudget = waitBudget
            self.latestPage = latestPage
            view.delegate = outcomes
        }

        func report(_ action: BridgeMessage.Action, _ payload: [String: JSONValue] = [:]) {
            guard let page = latestPage(), let facade = page.facade as? MindboxWebViewFacade else {
                Issue.record("no page to report from")
                return
            }

            page.webBridge(facade.bridge, didReceiveBridgeMessage: .pageRequest(action, payload))
        }

        func reload() {
            view.reload()
        }

        func attach() {
            window.isHidden = false
            window.addSubview(view)
        }

        func waitUntilLoaded() async {
            report(.ready)
            report(.contentRendered, ["count": .int(1)])
            await waitForAnOutcome()
            #expect(outcomes.events == [.loaded])
        }

        func waitForAnOutcome() async {
            _ = await pollUntil(deadline: 30, value: { outcomes.events }, condition: { !$0.isEmpty })
        }

        func waitUntilThePageStartsLoading() async {
            let hasStarted = await pollUntil(deadline: 30, value: { webView?.url != nil }, condition: { $0 })
            #expect(hasStarted, "the page never started to load")
        }

        func waitUntilThePageHasLoaded() async {
            await waitUntilThePageStartsLoading()
            let hasLoaded = await pollUntil(deadline: 30, value: { webView?.isLoading == false }, condition: { $0 })
            #expect(hasLoaded, "the page never finished loading")
        }

        func waitUntilThePageReceives(_ action: String) async {
            let received = await pollUntil(deadline: 30, value: { webView?.title ?? "" }, condition: { $0.contains(action) })
            #expect(received.contains(action), "the page never received \(action)")
        }

        private var webView: WKWebView? {
            (latestPage()?.facade as? MindboxWebViewFacade)?.makeView() as? WKWebView
        }

        func detach() {
            view.removeFromSuperview()
            window.isHidden = true
        }
    }

    private let pageRegistry = MindboxWebPageRegistry()
    let resolver: EmbeddedBlockResolverMock
    let center = NotificationCenter()
    let presenceBed: AppPresenceBed
    private let placeRegistry: EmbeddedBlockPlaceRegistry
    private var lastPage: EmbeddedBlockWebViewPage?
    private(set) var pagesBuilt = 0
    var pagesInRegistry: Int { pageRegistry.count }
    private var heldBlocks: [HeldBlock] = []
    private var heldPages: [HeldPage] = []

    init() {
        TestConfiguration.configure()
        resolver = EmbeddedBlockResolverMock(resolution: .content(Self.content))
        presenceBed = AppPresenceBed(center: center)
        placeRegistry = EmbeddedBlockPlaceRegistry(resolver: resolver,
                                                   budget: InappShowBudgetMock(),
                                                   notificationCenter: center,
                                                   fetchEmbeddedPlaces: { $0(nil) },
                                                   presence: presenceBed.presence)
    }

    func exercise(_ body: (Block) async -> Void) async {
        let waitBudget = EmbeddedBlockWaitBudgetBed()
        var held = HeldBlock()

        do {
            let provider = EmbeddedBlockWebViewProvider(placeSystemName: "release-test",
                                                        registry: placeRegistry,
                                                        inappService: InappRequestServiceMock(),
                                                        makePage: { [unowned self] content in
                                                            let page = EmbeddedBlockWebViewPage(content: content,
                                                                                                registry: pageRegistry)
                                                            pagesBuilt += 1
                                                            heldPages.append(HeldPage(page))
                                                            lastPage = page
                                                            return page
                                                        },
                                                        accounting: InappShowAccountingMock(),
                                                        reportFailure: { _, _, _, _ in },
                                                        reportUnansweredWait: { _ in },
                                                        appPresence: presenceBed.presence)
            let view = MindboxEmbeddedBlockView(placeSystemName: "release-test",
                                                height: 120,
                                                contentProvider: provider,
                                                placeMemory: EmbeddedBlockPlaceMemoryMock(),
                                                loadingStrategy: .placeholder,
                                                makeWaitBudget: { _, _ in waitBudget.budget })
            let block = Block(view: view, provider: provider, waitBudget: waitBudget, latestPage: { [weak self] in self?.lastPage })
            await body(block)

            held.view = view
            held.provider = provider
            lastPage = nil
            block.detach()
        }

        heldBlocks.append(held)
        await waitForRelease()
    }

    private func waitForRelease() async {
        _ = await pollUntil(deadline: 30, value: { isReleased }, condition: { $0 })
    }

    var isReleased: Bool {
        heldBlocks.allSatisfy { $0.view == nil && $0.provider == nil } && heldPages.allSatisfy(\.isReleased)
    }

    func expectReleased() {
        for (index, block) in heldBlocks.enumerated() {
            #expect(block.view == nil, "block \(index): container alive")
            #expect(block.provider == nil, "block \(index): provider alive")
        }
        for (index, page) in heldPages.enumerated() {
            #expect(page.page == nil, "page \(index): page alive")
            #expect(page.facade == nil, "page \(index): facade alive")
            #expect(page.webView == nil, "page \(index): WKWebView alive")
            #expect(page.bridge == nil, "page \(index): bridge alive")
        }
        #expect(pagesInRegistry == 0, "pages left in the registry")
    }

    func pushNewData() {
        let content = Self.content
        resolver.resolution = .content(EmbeddedBlockWebContent(inAppId: content.inAppId,
                                                               baseUrl: content.baseUrl,
                                                               contentUrl: content.contentUrl,
                                                               frequency: content.frequency,
                                                               tags: content.tags,
                                                               params: ["pushed": .bool(true)]))
        center.post(name: .mobileConfigDownloadConcluded,
                    object: nil,
                    userInfo: [Constants.Notification.configVersion: resolver.publishConfig()])
    }

    private static let pageShowingItsLastMessageInTheTitle = """
        <!doctype html><html><head><script>
        window.bridgeMessagesHandlers = { emit: function (message) { document.title = JSON.stringify(message); } };
        </script></head><body>release test</body></html>
        """

    static let content = EmbeddedBlockWebContent(
        inAppId: "release-inapp",
        baseUrl: "https://inapp.local/release",
        contentUrl: "data:text/html;base64,\(Data(pageShowingItsLastMessageInTheTitle.utf8).base64EncodedString())",
        frequency: .unlimited,
        tags: nil,
        params: [:])
}

//
//  DynamicParamsPreloaderTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 23.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("Dynamic params preloader")
struct DynamicParamsPreloaderTests {

    private let center = NotificationCenter()
    private let loaded: DynamicParamsLoadResult = .success(["html": .string("x")])

    init() {
        TestConfiguration.configure()
        SessionTemporaryStorage.shared.erase()
    }

    private func preloader(_ loader: HeldDynamicParamsLoader, timeout: TimeInterval = 3) -> DynamicParamsPreloader {
        DynamicParamsPreloader(timeout: timeout,
                               notificationCenter: center,
                               makeLoader: { _ in loader },
                               makeByOperationLoader: { _ in loader })
    }

    private func load(_ strategy: DynamicParamsLoadingStrategy,
                      with preloader: DynamicParamsPreloader,
                      inSession sessionEpoch: Int?) async -> DynamicParamsPreload {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: preloader.load(strategy, inSession: sessionEpoch))
            }
        }
    }

    private func endSession() {
        SessionTemporaryStorage.shared.$ledger.mutate { $0.isSessionEnding = true }
        center.post(name: .shouldDiscardInapps, object: nil)
    }

    private static let byUrl = DynamicParamsLoadingStrategy.byUrl(.init(url: URL(string: "https://example.com/p.json")!, params: ["html": "html"]))
    private static let byOperation = DynamicParamsLoadingStrategy.byOperation(ByOperationStub.strategy())

    @Test("An operation is not cut by the timeout of a file: it has limits of its own")
    func operationHasItsOwnLimits() async {
        let loader = HeldDynamicParamsLoader()
        let preloader = preloader(loader, timeout: 0.05)
        let epoch = SessionTemporaryStorage.shared.ledger.sessionEpoch

        async let result = load(Self.byOperation, with: preloader, inSession: epoch)
        try? await Task.sleep(nanoseconds: 200_000_000)
        loader.answer(loaded)

        #expect(await result == .loaded(["html": .string("x")]))
        #expect(loader.cancelCount == 0)
    }

    @Test("The end of the session cancels the load at once", arguments: [byUrl, byOperation])
    func sessionEndCancels(strategy: DynamicParamsLoadingStrategy) async {
        let loader = HeldDynamicParamsLoader()
        let preloader = preloader(loader)
        let epoch = SessionTemporaryStorage.shared.ledger.sessionEpoch

        async let result = load(strategy, with: preloader, inSession: epoch)
        _ = await pollUntil(value: { loader.isWaiting }, condition: { $0 })
        let endedAt = Date()
        endSession()

        #expect(await result == .sessionEnded)
        #expect(Date().timeIntervalSince(endedAt) < 1)
        #expect(loader.cancelCount == 1)
    }

    @Test("In a session that has already ended nothing is loaded")
    func endedSessionLoadsNothing() async {
        let loader = HeldDynamicParamsLoader()
        let epoch = SessionTemporaryStorage.shared.ledger.sessionEpoch
        SessionTemporaryStorage.shared.erase()

        #expect(await load(Self.byOperation, with: preloader(loader), inSession: epoch) == .sessionEnded)
        #expect(!loader.isWaiting)
    }

    @Test("An answer that lands after the session has ended is not used")
    func answerOfAnEndedSession() async {
        let loader = HeldDynamicParamsLoader()
        let preloader = preloader(loader)
        let epoch = SessionTemporaryStorage.shared.ledger.sessionEpoch

        async let result = load(Self.byOperation, with: preloader, inSession: epoch)
        _ = await pollUntil(value: { loader.isWaiting }, condition: { $0 })
        SessionTemporaryStorage.shared.erase()
        loader.answer(loaded)

        #expect(await result == .sessionEnded)
    }

    @Test("Without a session the load outlives its end")
    func loadWithoutASession() async {
        let loader = HeldDynamicParamsLoader()
        let preloader = preloader(loader)

        async let result = load(Self.byOperation, with: preloader, inSession: nil)
        _ = await pollUntil(value: { loader.isWaiting }, condition: { $0 })
        endSession()
        loader.answer(loaded)

        #expect(await result == .loaded(["html": .string("x")]))
    }
}

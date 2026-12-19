//
//  CartConfigWiringTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import class MindboxLogger.Locked
@testable import Mindbox

@Suite("Cart and the in-app config", .serialized)
@MainActor
struct CartConfigWiringTests {

    private final class HeldConfigAPI: InAppConfigurationAPI {
        @Locked private var held: [(InAppConfigurationAPIResult) -> Void] = []

        var isFetchPending: Bool { !held.isEmpty }

        init() {
            super.init(persistenceStorage: MockPersistenceStorage())
        }

        override func fetchConfig(completionQueue: DispatchQueue, completion: @escaping (InAppConfigurationAPIResult) -> Void) {
            held.append { result in completionQueue.async { completion(result) } }
        }

        func deliver(_ result: InAppConfigurationAPIResult) {
            guard !held.isEmpty else { return }
            held.removeFirst()(result)
        }
    }

    private final class StubConfigRepository: InAppConfigurationRepository {
        private let cache: Data?

        init(cache: Data?) {
            self.cache = cache
        }

        override func fetchConfigFromCache() -> Data? { cache }
        override func saveConfigToCache(_ data: Data) {}
        override func clean() {}
    }

    private final class ConclusionCounter {
        let center = NotificationCenter()
        @Locked private(set) var count = 0
        private var observer: NSObjectProtocol?

        init() {
            observer = center.addObserver(forName: .mobileConfigDownloadConcluded, object: nil, queue: nil) { [weak self] _ in
                self?.count += 1
            }
        }

        deinit {
            observer.map(center.removeObserver)
        }
    }

    private let items = #"[{"count":1}]"#

    private func conclude(_ result: InAppConfigurationAPIResult, cache: Data? = nil, whileCartIsCalled bed: CartTestBed) async throws {
        let api = HeldConfigAPI()
        let counter = ConclusionCounter()
        let storage = DI.injectOrFail(PersistenceStorage.self)
        storage.deviceUUID = "00000000-0000-0000-0000-000000000000"
        let filter = DI.injectOrFail(InappFilterProtocol.self)
        let manager = InAppConfigurationManager(
            inAppConfigAPI: api,
            inAppConfigRepository: StubConfigRepository(cache: cache),
            inappMapper: DI.injectOrFail(InappMapperProtocol.self),
            persistenceStorage: storage,
            featureToggleManager: DI.injectOrFail(FeatureToggleManager.self),
            webViewPrewarmService: DI.injectOrFail(InAppWebViewPrewarmServiceProtocol.self),
            inappFilterService: filter,
            requestedInappBuilder: RequestedInappBuilder(inappFilterService: filter,
                                                         dataFacade: DI.injectOrFail(InAppConfigurationDataFacadeProtocol.self)),
            configWaitBudget: 5,
            now: { ProcessInfo.processInfo.systemUptime },
            notificationCenter: counter.center
        )

        manager.prepareConfiguration()
        _ = await pollUntil(value: { api.isFetchPending }, condition: { $0 })

        bed.call(CartTestBed.body(items))
        await bed.settle()
        #expect(bed.storedCart == nil, "the cart operation waits while the config is not concluded")

        api.deliver(result)
        _ = await pollUntil(value: { counter.count }, condition: { $0 > 0 })
        await bed.settle()
    }

    private func configData(setCart: String?) -> Data {
        let operations = setCart.map { #"{"setCart":{"systemName":"\#($0)"}}"# } ?? #"{"viewProduct":{"systemName":"ViewProduct"}}"#
        return Data(#"{"inapps":[],"settings":{"operations":\#(operations)}}"#.utf8)
    }

    @Test("A concluded config with a matching setCart name applies the waiting cart operation")
    func matchingConfigAppliesTheWaitingOperation() async throws {
        let bed = CartTestBed(setCartName: nil)

        try await withCartService(bed.service) {
            try await conclude(.data(configData(setCart: "setcart")), whileCartIsCalled: bed)

            #expect(bed.storedCart == CartTestBed.json(items))
        }
    }

    @Test("A concluded config with another setCart name stores nothing")
    func otherNameInTheConfigStoresNothing() async throws {
        let bed = CartTestBed(setCartName: nil)

        try await withCartService(bed.service) {
            try await conclude(.data(configData(setCart: "AnotherName")), whileCartIsCalled: bed)

            #expect(bed.storedCart == nil)
        }
    }

    @Test("A concluded config without setCart stores nothing")
    func configWithoutSetCartStoresNothing() async throws {
        let bed = CartTestBed(setCartName: nil)

        try await withCartService(bed.service) {
            try await conclude(.data(configData(setCart: nil)), whileCartIsCalled: bed)

            #expect(bed.storedCart == nil)
        }
    }

    @Test("A download that brings no config concludes the wait and stores nothing")
    func emptyDownloadStoresNothing() async throws {
        let bed = CartTestBed(setCartName: nil)

        try await withCartService(bed.service) {
            try await conclude(.empty, whileCartIsCalled: bed)

            #expect(bed.storedCart == nil)
        }
    }

    @Test("A failed download without a cache concludes the wait and stores nothing")
    func failedDownloadStoresNothing() async throws {
        let bed = CartTestBed(setCartName: nil)

        try await withCartService(bed.service) {
            try await conclude(.error(MindboxError.connectionError), whileCartIsCalled: bed)

            #expect(bed.storedCart == nil)
        }
    }

    @Test("A failed download with a cached config that names setCart applies the waiting cart operation")
    func failedDownloadWithCachedConfigAppliesTheWaitingOperation() async throws {
        let bed = CartTestBed(setCartName: nil)

        try await withCartService(bed.service) {
            try await conclude(.error(MindboxError.connectionError), cache: configData(setCart: "SetCart"), whileCartIsCalled: bed)

            #expect(bed.storedCart == CartTestBed.json(items))
        }
    }
}

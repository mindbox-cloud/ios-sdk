//
//  CartInitializationTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import Mindbox

@Suite("Cart and SDK initialization", .serialized)
@MainActor
struct CartInitializationTests {

    private let items = #"[{"count":3}]"#
    private let newerItems = #"[{"count":4}]"#

    private func configuration(endpoint: String = "cart-endpoint",
                               domain: String = "api.mindbox.ru",
                               shouldCreateCustomer: Bool = true) throws -> MBConfiguration {
        try MBConfiguration(endpoint: endpoint, domain: domain, shouldCreateCustomer: shouldCreateCustomer)
    }

    private func initialize(_ coreController: CoreController, with configuration: MBConfiguration) async {
        coreController.initialization(configuration: configuration)
        await withCheckedContinuation { continuation in
            coreController.controllerQueue.async { continuation.resume() }
        }
    }

    private func withInitializedSdk(_ bed: CartTestBed,
                                    _ body: (CoreController, PersistenceStorage) async throws -> Void) async throws {
        try await withCartService(bed.service) {
            let storage = DI.injectOrFail(PersistenceStorage.self)
            storage.reset()
            let coreController = DI.injectOrFail(CoreController.self)
            try? DI.injectOrFail(DatabaseRepositoryProtocol.self).erase()
            EmbeddedBlockAppPresence.shared.reset()

            try await body(coreController, storage)

            storage.reset()
            storage.userVisitCount = 0
            SessionTemporaryStorage.shared.erase()
            SessionTemporaryStorage.shared.isInstalledFromPersistenceStorageBeforeInitSDK = false
        }
    }

    private func storeCart(in bed: CartTestBed) async {
        bed.call(CartTestBed.body(items))
        await bed.settle()
    }

    @Test("A different endpoint resets the cart state")
    func differentEndpointResetsTheCart() async throws {
        let bed = CartTestBed()
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration(endpoint: "first-endpoint"))
            await storeCart(in: bed)
            #expect(bed.storedCart == CartTestBed.json(items))
            let broadcastsBefore = bed.page.received.count

            await initialize(core, with: try configuration(endpoint: "second-endpoint"))
            await bed.settle()

            #expect(bed.storage.cart == nil)
            #expect(bed.service.currentCartJSON() == "[]")
            #expect(bed.page.received.count == broadcastsBefore, "a reset broadcasts nothing")
        }
    }

    @Test("A different domain resets the cart state")
    func differentDomainResetsTheCart() async throws {
        let bed = CartTestBed()
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration(domain: "api.mindbox.ru"))
            await storeCart(in: bed)

            await initialize(core, with: try configuration(domain: "api.mindbox.io"))
            await bed.settle()

            #expect(bed.storage.cart == nil)
            #expect(bed.service.currentCartJSON() == "[]")
        }
    }

    @Test("After a reset by initialization the operation name is forgotten until the next config concludes")
    func operationNameIsForgottenAfterTheReset() async throws {
        let bed = CartTestBed()
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration(endpoint: "first-endpoint"))
            await initialize(core, with: try configuration(endpoint: "second-endpoint"))

            bed.call(CartTestBed.body(newerItems))
            await bed.settle()
            #expect(bed.storedCart == nil)

            bed.service.configDidConclude(setCartOperationName: "SetCart")
            await bed.settle()

            #expect(bed.storedCart == CartTestBed.json(newerItems))
        }
    }

    @Test("A cart call made right after initialization with another endpoint is kept")
    func callRightAfterInitializationWithAnotherEndpointIsKept() async throws {
        let bed = CartTestBed()
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration(endpoint: "first-endpoint"))
            await storeCart(in: bed)

            core.controllerQueue.suspend()
            core.initialization(configuration: try configuration(endpoint: "second-endpoint"))
            bed.call(CartTestBed.body(newerItems))
            await bed.settle()
            core.controllerQueue.resume()
            await withCheckedContinuation { continuation in
                core.controllerQueue.async { continuation.resume() }
            }
            await bed.settle()
            #expect(bed.storage.cart == nil, "the cart of the first endpoint is dropped")

            bed.service.configDidConclude(setCartOperationName: "SetCart")
            await bed.settle()

            #expect(bed.storedCart == CartTestBed.json(newerItems))
        }
    }

    @Test("A call waiting for the config is dropped by the reset")
    func waitingCallIsDroppedByTheReset() async throws {
        let bed = CartTestBed(setCartName: nil)
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration(endpoint: "first-endpoint"))
            bed.call(CartTestBed.body(items))

            await initialize(core, with: try configuration(endpoint: "second-endpoint"))
            bed.service.configDidConclude(setCartOperationName: "SetCart")
            await bed.settle()

            #expect(bed.storedCart == nil)
        }
    }

    @Test("A call made before the reset is not applied after it")
    func callMadeBeforeTheResetIsNotAppliedAfterIt() async throws {
        let bed = CartTestBed()
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration(endpoint: "first-endpoint"))
            let number = bed.service.nextCallNumber()

            await initialize(core, with: try configuration(endpoint: "second-endpoint"))
            bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(items), callNumber: number)
            bed.service.configDidConclude(setCartOperationName: "SetCart")
            await bed.settle()

            #expect(bed.storedCart == nil)
        }
    }

    @Test("Initialization that only changes shouldCreateCustomer keeps the cart")
    func shouldCreateCustomerChangeKeepsTheCart() async throws {
        let bed = CartTestBed()
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration(shouldCreateCustomer: true))
            await storeCart(in: bed)

            await initialize(core, with: try configuration(shouldCreateCustomer: false))
            bed.call(CartTestBed.body(newerItems))
            await bed.settle()

            #expect(bed.storedCart == CartTestBed.json(newerItems), "the operation name is still known, so the call is applied at once")
        }
    }

    @Test("Initialization with the same configuration keeps the cart")
    func sameConfigurationKeepsTheCart() async throws {
        let bed = CartTestBed()
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration())
            await storeCart(in: bed)

            await initialize(core, with: try configuration())
            await bed.settle()

            #expect(bed.storedCart == CartTestBed.json(items))
        }
    }

    @Test("The very first initialization resets nothing")
    func firstInitializationResetsNothing() async throws {
        let storage = MockPersistenceStorage()
        storage.cart = items
        let bed = CartTestBed(storage: storage)
        try await withInitializedSdk(bed) { core, sdkStorage in
            #expect(sdkStorage.configuration == nil)

            await initialize(core, with: try configuration())
            bed.call(CartTestBed.body(newerItems))
            await bed.settle()

            #expect(bed.storedCart == CartTestBed.json(newerItems), "the name is still known: nothing was reset")
        }
    }

    @Test("The very first initialization keeps a cart stored earlier")
    func firstInitializationKeepsAStoredCart() async throws {
        let storage = MockPersistenceStorage()
        storage.cart = items
        let bed = CartTestBed(storage: storage)
        try await withInitializedSdk(bed) { core, _ in
            await initialize(core, with: try configuration())
            await bed.settle()

            #expect(bed.storedCart == CartTestBed.json(items))
        }
    }
}

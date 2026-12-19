//
//  CartPersistenceTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import Mindbox

@Suite("Cart persistence", .serialized)
@MainActor
struct CartPersistenceTests {

    private let items = #"[{"count":5,"product":{"ids":{"website":"9"}}}]"#

    private func withIsolatedDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
        let suiteName = "cart-persistence-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let saved = MBPersistenceStorage.defaults
        defer {
            MBPersistenceStorage.defaults = saved
            defaults.removePersistentDomain(forName: suiteName)
        }

        try await body(defaults)
    }

    @Test("The real storage keeps the cart across instances over the same defaults")
    func realStorageKeepsTheCart() async throws {
        try await withIsolatedDefaults { defaults in
            let first = MBPersistenceStorage(defaults: defaults)
            first.cart = items

            let second = MBPersistenceStorage(defaults: defaults)

            #expect(second.cart == items)
        }
    }

    @Test("A fresh service over the real storage returns the cart after a restart")
    func freshServiceOverRealStorageReturnsTheCart() async throws {
        try await withIsolatedDefaults { defaults in
            let storage = MBPersistenceStorage(defaults: defaults)
            let service = CartService(persistenceStorage: storage, webPageRegistry: MindboxWebPageRegistry())
            service.configDidConclude(setCartOperationName: "SetCart")
            service.handleOperation(name: "SetCart", body: CartTestBed.body(items), callNumber: service.nextCallNumber())
            _ = service.currentCartJSON()

            let restarted = CartService(persistenceStorage: MBPersistenceStorage(defaults: defaults),
                                        webPageRegistry: MindboxWebPageRegistry())

            #expect(CartTestBed.json(restarted.currentCartJSON()) == CartTestBed.json(items))
        }
    }

    @Test("The unit-test reset clears the cart of the real storage and softReset does not")
    func realStorageResetClearsTheCartAndSoftResetDoesNot() async throws {
        try await withIsolatedDefaults { defaults in
            let storage = MBPersistenceStorage(defaults: defaults)
            storage.cart = items

            storage.softReset()
            #expect(storage.cart == items)

            storage.reset()
            #expect(storage.cart == nil)
        }
    }

    @Test("The unit-test reset clears the cart of the mock storage and softReset does not")
    func mockStorageResetClearsTheCartAndSoftResetDoesNot() {
        let storage = MockPersistenceStorage()
        storage.cart = items

        storage.softReset()
        #expect(storage.cart == items)

        storage.reset()
        #expect(storage.cart == nil)
    }
}

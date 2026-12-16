//
//  CartOperationApiTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import Mindbox

@Suite("Cart and the public operation API", .serialized)
@MainActor
struct CartOperationApiTests {

    private let items = #"[{"count":1,"priceOfLine":null,"product":{"ids":{"website":"1"}}}]"#
    private let itemsWithoutNulls = #"[{"count":1,"product":{"ids":{"website":"1"}}}]"#

    private func withSdk(_ bed: CartTestBed, _ body: () async throws -> Void) async rethrows {
        try await withCartService(bed.service) {
            DI.injectOrFail(PersistenceStorage.self).reset()
            try? DI.injectOrFail(DatabaseRepositoryProtocol.self).erase()
            Mindbox.shared.assembly()
            EmbeddedBlockAppPresence.shared.reset()

            try await body()

            DI.injectOrFail(PersistenceStorage.self).reset()
        }
    }

    private func waitForCart(in bed: CartTestBed) async {
        _ = await pollUntil(value: { bed.service.currentCartJSON() }, condition: { $0 != "[]" })
        await bed.settle()
    }

    @Test("An async operation called by the app changes the cart")
    func asyncOperationFromTheAppChangesTheCart() async {
        let bed = CartTestBed()
        await withSdk(bed) {
            Mindbox.shared.executeAsyncOperation(operationSystemName: "SetCart", json: CartTestBed.body(items))
            await waitForCart(in: bed)

            #expect(bed.storedCart == CartTestBed.json(itemsWithoutNulls))
            #expect(bed.broadcastCarts == [CartTestBed.json(itemsWithoutNulls)])
        }
    }

    @Test("A sync operation called by the app changes the cart without waiting for the response")
    func syncOperationFromTheAppChangesTheCart() async {
        let bed = CartTestBed()
        await withSdk(bed) {
            Mindbox.shared.executeSyncOperation(operationSystemName: "SetCart", json: CartTestBed.body(items)) { _ in }
            await waitForCart(in: bed)

            #expect(bed.storedCart == CartTestBed.json(itemsWithoutNulls))
        }
    }

    @Test("An operation called by the app under another name leaves the cart alone")
    func otherOperationFromTheAppChangesNothing() async throws {
        let bed = CartTestBed()
        await withSdk(bed) {
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Other.Operation", json: CartTestBed.body(items))
            Mindbox.shared.executeAsyncOperation(operationSystemName: "SetCart", json: CartTestBed.body("[]"))
            _ = await pollUntil(value: { bed.storedCart }, condition: { $0 != nil })
            await bed.settle()

            #expect(bed.storedCart == .array([]), "only the SetCart call, which came after the other one, wrote the cart")
            #expect(bed.broadcastCarts == [.array([])])
        }
    }

    @Test("A body built with productListItems produces a cart")
    func productListItemsBodyProducesACart() async {
        let bed = CartTestBed()
        await withSdk(bed) {
            let body = OperationBodyRequest()
            body.productListItems = [
                ProductListRequest(product: ProductRequest(ids: IDS(["website": "77"])), count: 2, pricePerItem: 10, priceOfLine: 20)
            ]

            Mindbox.shared.executeAsyncOperation(operationSystemName: "SetCart", operationBody: body)
            await waitForCart(in: bed)

            guard case .array(let cart)? = bed.storedCart, case .object(let item)? = cart.first else {
                Issue.record("the cart is not an array of objects: \(String(describing: bed.storedCart))")
                return
            }
            #expect(cart.count == 1)
            #expect(item["count"] == .int(2))
            #expect(item["priceOfLine"] == .int(20))
            #expect(item["product"] == .object(["ids": .object(["website": .string("77")])]))
        }
    }

    @Test("A body built with a catalog productList does not change the cart")
    func catalogProductListBodyDoesNotChangeTheCart() async {
        let bed = CartTestBed()
        await withSdk(bed) {
            let body = OperationBodyRequest()
            body.productList = CatalogProductListRequest(items: [ItemRequest(product: ProductRequest(ids: IDS(["website": "5"])))])
            Mindbox.shared.executeAsyncOperation(operationSystemName: "SetCart", operationBody: body)

            let sentinel = OperationBodyRequest()
            sentinel.productListItems = []
            Mindbox.shared.executeAsyncOperation(operationSystemName: "SetCart", operationBody: sentinel)
            _ = await pollUntil(value: { bed.storedCart }, condition: { $0 != nil })
            await bed.settle()

            #expect(bed.storedCart == .array([]), "only the sentinel wrote the cart, the catalog body did not")
            #expect(bed.broadcastCarts == [.array([])])
        }
    }
}

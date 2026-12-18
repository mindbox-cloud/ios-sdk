//
//  CartServiceTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import Mindbox

@Suite("Cart service", .tags(.webView))
@MainActor
struct CartServiceTests {

    private let twoItems = #"[{"product":{"ids":{"website":"1"}},"count":2},{"product":{"ids":{"website":"2"}},"count":1}]"#

    @Test("A cart operation stores the product list and tells the pages")
    func cartOperationStoresAndBroadcasts() async {
        let bed = CartTestBed()

        bed.call(CartTestBed.body(twoItems))
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(twoItems))
        #expect(bed.broadcastCarts == [CartTestBed.json(twoItems)])
    }

    @Test("The operation name is compared without case", arguments: ["SetCart", "setcart", "SETCART", "sEtCaRt"])
    func operationNameIgnoresCase(name: String) async {
        let bed = CartTestBed(setCartName: "SetCart")

        bed.call(name, CartTestBed.body(twoItems))
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(twoItems))
    }

    @Test("The configured name is compared without case either")
    func configuredNameIgnoresCase() async {
        let bed = CartTestBed(setCartName: "SETCART")

        bed.call("setCart", CartTestBed.body(twoItems))
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(twoItems))
    }

    @Test("An empty product list empties the cart and broadcasts an empty array")
    func emptyProductListEmptiesTheCart() async {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(twoItems))

        bed.call(CartTestBed.body("[]"))
        await bed.settle()

        #expect(bed.storedCart == .array([]))
        #expect(bed.broadcastCarts.last == .array([]))
        #expect(bed.service.currentCartJSON() == "[]")
    }

    @Test("A broadcast carries the cart under the cart key and the cart.changed action")
    func broadcastShape() async throws {
        let bed = CartTestBed()

        bed.call(CartTestBed.body(#"[{"count":1}]"#))
        await bed.settle()

        let received = try #require(bed.page.received.first)
        #expect(received.action.rawValue == "cart.changed")
        #expect(received.payload == .object(["cart": .array([.object(["count": .int(1)])])]))
    }

    @Test("A product list that is not an array leaves the cart alone, broadcasts nothing and logs a warning", arguments: [
        #"{"customer":{"email":"a@b.c"}}"#,
        #"{"productList":null}"#,
        #"{"productList":{"items":[]}}"#,
        #"{"productList":"[]"}"#,
        #"{"productList":5}"#,
        #"[1,2,3]"#,
        "not json"
    ])
    func invalidProductListChangesNothing(body: String) async {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(twoItems))
        await bed.settle()
        let before = bed.storedCart
        let broadcastsBefore = bed.broadcastCarts.count

        bed.call(body)
        await bed.settle()

        #expect(bed.storedCart == before)
        #expect(bed.broadcastCarts.count == broadcastsBefore)
        #expect(bed.logs.filter { $0.contains("has no productList array") }.count == 1)
    }

    @Test("Another operation name without a product list array logs nothing")
    func otherOperationNameWithoutProductListLogsNothing() async {
        let bed = CartTestBed()

        bed.call("AddToWishlist", #"{"customer":{"email":"a@b.c"}}"#)
        await bed.settle()

        #expect(bed.logs.isEmpty)
    }

    @Test("Another operation name changes nothing even with a product list array")
    func otherOperationNameChangesNothing() async {
        let bed = CartTestBed()

        bed.call("AddToWishlist", CartTestBed.body(twoItems))
        await bed.settle()

        #expect(bed.storedCart == nil)
        #expect(bed.page.received.isEmpty)
    }

    @Test("Without a configured name no operation changes the cart and an earlier cart stays")
    func noConfiguredNameChangesNothing() async {
        let storage = MockPersistenceStorage()
        storage.cart = #"[{"count":7}]"#
        let bed = CartTestBed(storage: storage, setCartName: nil)
        bed.service.configDidConclude(setCartOperationName: nil)

        bed.call("SetCart", CartTestBed.body(twoItems))
        bed.call("", CartTestBed.body(twoItems))
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(#"[{"count":7}]"#))
        #expect(bed.page.received.isEmpty)
    }

    @Test("Null fields are dropped at every depth and everything else is passed through")
    func nullFieldsAreDropped() async {
        let bed = CartTestBed()
        let raw = #"[{"count":2,"priceOfLine":null,"pricePerItem":19.5,"product":{"ids":{"website":"7","other":null},"name":null,"tags":["a","b"],"nested":{"deep":{"x":null,"y":true}}},"gone":null}]"#
        let expected = #"[{"count":2,"pricePerItem":19.5,"product":{"ids":{"website":"7"},"tags":["a","b"],"nested":{"deep":{"y":true}}}}]"#

        bed.call(CartTestBed.body(raw))
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(expected))
        #expect(bed.broadcastCarts == [CartTestBed.json(expected)])
    }

    @Test("A key whose value is null does not appear in the stored string")
    func nullKeyIsAbsentFromTheStoredString() async {
        let bed = CartTestBed()

        bed.call(CartTestBed.body(#"[{"a":null,"b":{"c":null}}]"#))
        await bed.settle()

        let stored = bed.storage.cart ?? ""
        #expect(!stored.contains("\"a\""))
        #expect(!stored.contains("\"c\""))
        #expect(bed.storedCart == CartTestBed.json(#"[{"b":{}}]"#))
    }

    @Test("Ids, counts, prices and nested objects are passed through unchanged")
    func nonNullFieldsAreUnchanged() async {
        let bed = CartTestBed()
        let raw = #"[{"product":{"ids":{"website":"abc"},"sku":{"ids":{"ean":"42"}}},"count":3,"pricePerItem":9.99,"priceOfLine":29.97,"customFields":{"color":"red","size":42,"flag":false}}]"#

        bed.call(CartTestBed.body(raw))
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(raw))
    }

    @Test("The cart survives a restart: a fresh service over the same storage returns it")
    func cartSurvivesRestart() async {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(twoItems))
        await bed.settle()

        let restarted = CartService(persistenceStorage: bed.storage, webPageRegistry: MindboxWebPageRegistry())

        #expect(CartTestBed.json(restarted.currentCartJSON()) == CartTestBed.json(twoItems))
    }

    @Test("With nothing stored the current cart is an empty array")
    func nothingStoredMeansEmptyArray() {
        let service = CartService(persistenceStorage: MockPersistenceStorage(), webPageRegistry: MindboxWebPageRegistry())

        #expect(service.currentCartJSON() == "[]")
    }

    @Test("The same cart written twice is broadcast twice")
    func sameCartIsBroadcastEveryTime() async {
        let bed = CartTestBed()

        bed.call(CartTestBed.body(twoItems))
        bed.call(CartTestBed.body(twoItems))
        await bed.settle()

        #expect(bed.broadcastCarts == [CartTestBed.json(twoItems), CartTestBed.json(twoItems)])
    }

    @Test("Several changes arrive in the order they were written")
    func changesArriveInOrder() async {
        let bed = CartTestBed()

        for count in 1...5 {
            bed.call(CartTestBed.body(#"[{"count":\#(count)}]"#))
        }
        await bed.settle()

        let counts = bed.broadcastCarts.compactMap { cart -> Int? in
            guard case .array(let items) = cart, case .object(let item)? = items.first, case .int(let count)? = item["count"] else { return nil }
            return count
        }
        #expect(counts == [1, 2, 3, 4, 5])
        #expect(bed.storedCart == CartTestBed.json(#"[{"count":5}]"#))
    }

    @Test("Every registered page hears the change")
    func everyPageHearsTheChange() async {
        let bed = CartTestBed()
        let second = WebPageSpy()
        bed.registry.register(second)

        bed.call(CartTestBed.body(#"[{"count":1}]"#))
        await bed.settle()

        #expect(bed.page.received.map(\.action) == [.cartChanged])
        #expect(second.received.map(\.action) == [.cartChanged])
    }

    @Test("The cart change does not require the user to be present")
    func cartChangedDoesNotRequireUserPresence() {
        #expect(BridgeMessage.Action.cartChanged.rawValue == "cart.changed")
        #expect(BridgeMessage.Action.cartChanged.requiresUserPresence == false)
    }
}

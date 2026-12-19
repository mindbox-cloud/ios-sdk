//
//  CartServiceLifecycleTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import Mindbox

@Suite("Cart service lifecycle", .tags(.webView))
@MainActor
struct CartServiceLifecycleTests {

    private let items = #"[{"count":1}]"#
    private let newerItems = #"[{"count":2}]"#

    private func countOf(_ cart: JSONValue?) -> Int? {
        guard case .array(let items)? = cart, case .object(let item)? = items.first, case .int(let count)? = item["count"] else { return nil }
        return count
    }

    @Test("A cart operation before the config is applied once the config concludes with a matching name")
    func operationBeforeConfigIsAppliedOnConclusion() async {
        let bed = CartTestBed(setCartName: nil)

        bed.call("SetCart", CartTestBed.body(items))
        await bed.settle()
        #expect(bed.storedCart == nil)
        #expect(bed.page.received.isEmpty)

        bed.service.configDidConclude(setCartOperationName: "setcart")
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(items))
        #expect(bed.broadcastCarts == [CartTestBed.json(items)])
    }

    @Test("Two cart operations before the config: the second one wins")
    func secondOperationBeforeConfigWins() async {
        let bed = CartTestBed(setCartName: nil)

        bed.call("SetCart", CartTestBed.body(items))
        bed.call("SetCart", CartTestBed.body(newerItems))
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(countOf(bed.storedCart) == 2)
    }

    @Test("A later call without a product list array before the config does not replace the waiting one", arguments: [
        #"{"productList":{"count":2}}"#,
        #"{"customer":{"email":"a@b.c"}}"#,
        "not json"
    ])
    func callWithoutProductListDoesNotReplaceTheWaitingOne(laterBody: String) async {
        let bed = CartTestBed(setCartName: nil)

        bed.call("SetCart", CartTestBed.body(items))
        bed.call("SetCart", laterBody)
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(items))
        #expect(bed.broadcastCarts == [CartTestBed.json(items)])
    }

    @Test("Operations before the config with a name the config does not use store nothing")
    func operationsBeforeConfigWithAnotherNameStoreNothing() async {
        let bed = CartTestBed(setCartName: nil)

        bed.call("SetCart", CartTestBed.body(items))
        bed.service.configDidConclude(setCartOperationName: "OtherCartName")
        await bed.settle()

        #expect(bed.storedCart == nil)
        #expect(bed.page.received.isEmpty)
    }

    @Test("Operations before a config without setCart store nothing")
    func operationsBeforeConfigWithoutSetCartStoreNothing() async {
        let storage = MockPersistenceStorage()
        let bed = CartTestBed(storage: storage, setCartName: nil)

        bed.call("SetCart", CartTestBed.body(items))
        bed.service.configDidConclude(setCartOperationName: nil)
        await bed.settle()

        #expect(storage.cart == nil)
        #expect(bed.page.received.isEmpty)
    }

    @Test("Waiting calls under another name do not disturb the matching one")
    func waitingCallsUnderOtherNamesAreIgnored() async {
        let bed = CartTestBed(setCartName: nil)

        bed.call("SetCart", CartTestBed.body(items))
        bed.call("Other", CartTestBed.body(newerItems))
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(countOf(bed.storedCart) == 1)
        #expect(bed.broadcastCarts.count == 1)
    }

    @Test("A call waiting for a config that concluded with another name is dropped for good", arguments: [Optional("OtherCartName"), nil])
    func waitingCallIsDroppedWhenTheConfigConcludesWithoutAMatch(firstConfigName: String?) async {
        let bed = CartTestBed(setCartName: nil)
        bed.call(CartTestBed.body(items))

        bed.service.configDidConclude(setCartOperationName: firstConfigName)
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(bed.storedCart == nil)
        #expect(bed.page.received.isEmpty)

        bed.call(CartTestBed.body(newerItems))
        await bed.settle()

        #expect(countOf(bed.storedCart) == 2)
        #expect(bed.broadcastCarts.count == 1)
    }

    @Test("A call that is older than the one already written is skipped")
    func olderCallDoesNotOverwriteNewerCart() async {
        let bed = CartTestBed()
        let older = bed.service.nextCallNumber()
        let newer = bed.service.nextCallNumber()

        bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(newerItems), callNumber: newer)
        bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(items), callNumber: older)
        await bed.settle()

        #expect(countOf(bed.storedCart) == 2)
        #expect(bed.broadcastCarts.count == 1)
    }

    @Test("Call numbers only grow")
    func callNumbersIncrease() {
        let service = CartService(persistenceStorage: MockPersistenceStorage(), webPageRegistry: MindboxWebPageRegistry())

        let numbers = (0..<20).map { _ in service.nextCallNumber() }

        #expect(numbers == numbers.sorted())
        #expect(Set(numbers).count == numbers.count)
    }

    @Test("An older call that arrives late before the config does not beat a newer waiting one")
    func olderWaitingCallDoesNotBeatNewerOne() async {
        let bed = CartTestBed(setCartName: nil)
        let older = bed.service.nextCallNumber()
        let newer = bed.service.nextCallNumber()

        bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(newerItems), callNumber: newer)
        bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(items), callNumber: older)
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(countOf(bed.storedCart) == 2)
    }

    @Test("Calls from many threads leave the cart of the latest call")
    func concurrentCallsLeaveTheLatest() async {
        let bed = CartTestBed()
        let service = bed.service

        let numbers = await withTaskGroup(of: Int.self) { group in
            for _ in 1...40 {
                group.addTask {
                    let number = service.nextCallNumber()
                    service.handleOperation(name: "SetCart", body: CartTestBed.body(#"[{"count":\#(number)}]"#), callNumber: number)
                    return number
                }
            }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        await bed.settle()

        #expect(numbers.count == 40)
        #expect(countOf(bed.storedCart) == numbers.max())
        #expect(bed.storedCart == bed.broadcastCarts.last)
    }

    // MARK: - Reset

    @Test("A reset clears the stored cart")
    func resetClearsTheStoredCart() async {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        await bed.settle()
        let broadcastsBefore = bed.page.received.count

        bed.service.reset()
        await bed.settle()

        #expect(bed.storage.cart == nil)
        #expect(bed.service.currentCartJSON() == "[]")
        #expect(bed.page.received.count == broadcastsBefore, "a reset is not a cart change")
    }

    @Test("After a reset the operation name is forgotten and cart operations wait for the next config")
    func afterResetOperationsWaitForTheConfig() async {
        let bed = CartTestBed()
        bed.service.reset()

        bed.call(CartTestBed.body(items))
        await bed.settle()
        #expect(bed.storedCart == nil)

        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(bed.storedCart == CartTestBed.json(items))
    }

    @Test("A reset drops the calls that were waiting for the config")
    func resetDropsWaitingCalls() async {
        let bed = CartTestBed(setCartName: nil)
        bed.call(CartTestBed.body(items))

        bed.service.reset()
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(bed.storedCart == nil)
        #expect(bed.page.received.isEmpty)
    }

    @Test("A call made before the reset is not applied after it")
    func callBeforeResetIsNotAppliedAfterIt() async {
        let bed = CartTestBed()
        let number = bed.service.nextCallNumber()

        bed.service.reset()
        bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(items), callNumber: number)
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(bed.storedCart == nil)
        #expect(bed.page.received.isEmpty)
    }

    @Test("A call made before the reset and waiting for the config is not applied after the reset")
    func waitingCallBeforeResetIsNotAppliedAfterIt() async {
        let bed = CartTestBed(setCartName: nil)
        let number = bed.service.nextCallNumber()

        bed.service.reset()
        bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(items), callNumber: number)
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(bed.storedCart == nil)
    }

    @Test("A call made after the reset works as usual once the config concludes")
    func callAfterResetIsApplied() async {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        bed.service.reset()

        bed.call(CartTestBed.body(newerItems))
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(countOf(bed.storedCart) == 2)
    }

    @Test("The config concluding with another name after a reset stores nothing")
    func configWithAnotherNameAfterResetStoresNothing() async {
        let bed = CartTestBed()
        bed.service.reset()

        bed.call(CartTestBed.body(items))
        bed.service.configDidConclude(setCartOperationName: "NewName")
        await bed.settle()

        #expect(bed.storedCart == nil)
    }

    @Test("A reset and a call made before it are logged")
    func resetAndSkippedCallAreLogged() async {
        let bed = CartTestBed()
        let number = bed.service.nextCallNumber()

        bed.service.reset()
        bed.service.handleOperation(name: "SetCart", body: CartTestBed.body(items), callNumber: number)
        await bed.settle()

        #expect(bed.logs.contains { $0.hasPrefix("[Cart] Reset") })
        #expect(bed.logs.contains { $0.contains("'SetCart' was called before the cart reset") })
    }

    // MARK: - Initialization in progress

    @Test("A call made while an initialization is undecided waits and is applied when the cart is kept")
    func callDuringInitializationIsAppliedWhenTheCartIsKept() async {
        let bed = CartTestBed()
        let mark = bed.service.beginInitialization()

        bed.call(CartTestBed.body(items))
        await bed.settle()
        #expect(bed.storedCart == nil)

        bed.service.finishInitialization(mark, resetsCart: false)
        await bed.settle()

        #expect(countOf(bed.storedCart) == 1)
    }

    @Test("A call made while an initialization is undecided survives the reset and is applied by the next config")
    func callDuringInitializationSurvivesTheReset() async {
        let bed = CartTestBed()
        bed.call(CartTestBed.body(items))
        let mark = bed.service.beginInitialization()

        bed.call(CartTestBed.body(newerItems))
        bed.service.finishInitialization(mark, resetsCart: true)
        await bed.settle()
        #expect(bed.storage.cart == nil)

        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(countOf(bed.storedCart) == 2)
    }

    @Test("A config that concludes while an initialization is undecided does not apply the waiting call early")
    func configDuringInitializationDoesNotApplyEarly() async {
        let bed = CartTestBed(setCartName: nil)
        let mark = bed.service.beginInitialization()

        bed.call(CartTestBed.body(items))
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()
        #expect(bed.storedCart == nil)

        bed.service.finishInitialization(mark, resetsCart: false)
        await bed.settle()

        #expect(countOf(bed.storedCart) == 1)
    }

    @Test("A call without a product list array made while an initialization is undecided is logged when the cart is kept")
    func invalidCallDuringInitializationIsLoggedWhenTheCartIsKept() async {
        let bed = CartTestBed()
        let mark = bed.service.beginInitialization()

        bed.call("{}")
        bed.call("AddToWishlist", "{}")
        await bed.settle()
        #expect(bed.logs.isEmpty)

        bed.service.finishInitialization(mark, resetsCart: false)
        await bed.settle()

        #expect(bed.logs.filter { $0.contains("has no productList array") } == ["[Cart] Operation 'SetCart' has no productList array, the cart is unchanged"])
    }

    @Test("A call without a product list array made while an initialization is undecided is not logged after a reset")
    func invalidCallDuringInitializationIsNotLoggedAfterAReset() async {
        let bed = CartTestBed()
        let mark = bed.service.beginInitialization()

        bed.call("{}")
        bed.service.finishInitialization(mark, resetsCart: true)
        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(!bed.logs.contains { $0.contains("has no productList array") })
    }

    @Test("A config requested before the reset does not bring the operation name")
    func configRequestedBeforeTheResetIsIgnored() async {
        let bed = CartTestBed()
        let staleRequest = bed.service.markConfigRequest()
        bed.service.reset()

        bed.call(CartTestBed.body(items))
        bed.service.configDidConclude(setCartOperationName: "OldName", requestMark: staleRequest)
        await bed.settle()
        #expect(bed.storedCart == nil)

        bed.service.configDidConclude(setCartOperationName: "SetCart")
        await bed.settle()

        #expect(countOf(bed.storedCart) == 1)
    }
}

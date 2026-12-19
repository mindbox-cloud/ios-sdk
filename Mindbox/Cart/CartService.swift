//
//  CartService.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 15.12.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import MindboxLogger

protocol CartServiceProtocol: AnyObject {
    func nextCallNumber() -> Int
    func handleOperation(name: String, body: String, callNumber: Int)
    func markConfigRequest() -> Int
    func configDidConclude(setCartOperationName: String?, requestMark: Int)
    func beginInitialization() -> Int
    func finishInitialization(_ mark: Int, resetsCart: Bool)
    func currentCartJSON() -> String
}

final class CartService: CartServiceProtocol {

    private struct PendingCall {
        let name: String
        let body: String
        let number: Int
    }

    private static let emptyCart = "[]"

    private let persistenceStorage: PersistenceStorage
    private let webPageRegistry: MindboxWebPageRegistry
    private let log: (String, LogLevel) -> Void
    private let queue = DispatchQueue(label: "com.Mindbox.cartService")
    private let counterLock = NSLock()

    private var lastMark = 0
    private var lastWrittenNumber = 0
    private var resetBoundary = 0
    private var configBoundary = 0
    private var undecidedInitializations = 0
    private var hasConcluded = false
    private var setCartOperationName: String?
    private var pendingCalls: [String: PendingCall] = [:]
    private var invalidCallsDuringInitialization: [String] = []

    init(persistenceStorage: PersistenceStorage,
         webPageRegistry: MindboxWebPageRegistry = .shared,
         log: @escaping (String, LogLevel) -> Void = { Logger.common(message: $0, level: $1, category: .inAppMessages) }) {
        self.persistenceStorage = persistenceStorage
        self.webPageRegistry = webPageRegistry
        self.log = log
    }

    func nextCallNumber() -> Int {
        nextMark()
    }

    func markConfigRequest() -> Int {
        nextMark()
    }

    func handleOperation(name: String, body: String, callNumber: Int) {
        queue.async {
            guard callNumber > self.resetBoundary else {
                self.log("[Cart] Operation '\(name)' was called before the cart reset, the cart ignores it", .debug)
                return
            }

            let key = name.lowercased()

            guard self.hasConcluded, self.undecidedInitializations == 0 else {
                if let pending = self.pendingCalls[key], pending.number > callNumber { return }
                guard Self.cartItems(from: body) != nil else {
                    if self.hasConcluded { self.invalidCallsDuringInitialization.append(name) }
                    return
                }
                self.pendingCalls[key] = PendingCall(name: name, body: body, number: callNumber)
                return
            }

            guard key == self.setCartOperationName else { return }
            self.apply(name: name, body: body, callNumber: callNumber)
        }
    }

    func configDidConclude(setCartOperationName: String?, requestMark: Int) {
        queue.async {
            guard requestMark > self.configBoundary else {
                self.log("[Cart] Config requested before the cart reset is ignored", .debug)
                return
            }

            self.hasConcluded = true
            self.setCartOperationName = setCartOperationName?.lowercased()
            self.applyPendingCallIfReady()
        }
    }

    func beginInitialization() -> Int {
        let mark = nextMark()
        queue.async { self.undecidedInitializations += 1 }
        return mark
    }

    func finishInitialization(_ mark: Int, resetsCart: Bool) {
        let configBoundary = nextMark()

        queue.async {
            self.undecidedInitializations -= 1

            if resetsCart {
                self.persistenceStorage.cart = nil
                self.pendingCalls = self.pendingCalls.filter { $0.value.number > mark }
                self.invalidCallsDuringInitialization = []
                self.setCartOperationName = nil
                self.hasConcluded = false
                self.resetBoundary = max(self.resetBoundary, mark)
                self.lastWrittenNumber = max(self.lastWrittenNumber, mark)
                self.configBoundary = max(self.configBoundary, configBoundary)
                self.log("[Cart] Reset: another domain or endpoint", .info)
            }

            self.applyPendingCallIfReady()
        }
    }

    func currentCartJSON() -> String {
        queue.sync { persistenceStorage.cart ?? Self.emptyCart }
    }
}

private extension CartService {

    func nextMark() -> Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        lastMark += 1
        return lastMark
    }

    func applyPendingCallIfReady() {
        guard hasConcluded, undecidedInitializations == 0 else { return }

        let invalidCalls = invalidCallsDuringInitialization
        invalidCallsDuringInitialization = []
        invalidCalls.filter { $0.lowercased() == setCartOperationName }.forEach(logMissingProductList)

        let pending = pendingCalls
        pendingCalls = [:]

        guard let key = setCartOperationName, let call = pending[key] else { return }
        apply(name: call.name, body: call.body, callNumber: call.number)
    }

    func apply(name: String, body: String, callNumber: Int) {
        guard callNumber >= lastWrittenNumber else { return }

        guard let cart = Self.cartItems(from: body) else {
            logMissingProductList(name)
            return
        }

        guard let data = try? JSONSerialization.data(withJSONObject: cart, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        persistenceStorage.cart = json
        lastWrittenNumber = callNumber

        log("[Cart] Stored \(cart.count) item(s)", .info)

        broadcast(json)
    }

    func logMissingProductList(_ name: String) {
        log("[Cart] Operation '\(name)' has no productList array, the cart is unchanged", .error)
    }

    func broadcast(_ json: String) {
        guard let data = json.data(using: .utf8),
              let items = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return
        }

        let registry = webPageRegistry
        DispatchQueue.main.async {
            registry.broadcast(.cartChanged, payload: .object(["cart": items]), excluding: nil)
        }
    }

    static func cartItems(from body: String) -> [Any]? {
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["productList"] as? [Any] else {
            return nil
        }

        return items.map(removingNulls)
    }

    static func removingNulls(from value: Any) -> Any {
        if let object = value as? [String: Any] {
            return object.filter { !($0.value is NSNull) }.mapValues(removingNulls)
        }
        if let array = value as? [Any] {
            return array.map(removingNulls)
        }
        return value
    }
}

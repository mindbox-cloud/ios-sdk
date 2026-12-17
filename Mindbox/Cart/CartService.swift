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
    func configDidConclude(setCartOperationName: String?)
    func reset()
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
    private let queue = DispatchQueue(label: "com.Mindbox.cartService")
    private let counterLock = NSLock()

    private var lastCallNumber = 0
    private var lastWrittenNumber = 0
    private var resetBoundary = 0
    private var hasConcluded = false
    private var setCartOperationName: String?
    private var pendingCalls: [String: PendingCall] = [:]

    init(persistenceStorage: PersistenceStorage,
         webPageRegistry: MindboxWebPageRegistry = .shared) {
        self.persistenceStorage = persistenceStorage
        self.webPageRegistry = webPageRegistry
    }

    func nextCallNumber() -> Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        lastCallNumber += 1
        return lastCallNumber
    }

    func handleOperation(name: String, body: String, callNumber: Int) {
        queue.async {
            guard callNumber > self.resetBoundary else { return }

            let key = name.lowercased()

            guard self.hasConcluded else {
                if let pending = self.pendingCalls[key], pending.number > callNumber { return }
                guard Self.cartItems(from: body) != nil else { return }
                self.pendingCalls[key] = PendingCall(name: name, body: body, number: callNumber)
                return
            }

            guard key == self.setCartOperationName else { return }
            self.apply(name: name, body: body, callNumber: callNumber)
        }
    }

    func configDidConclude(setCartOperationName: String?) {
        queue.async {
            self.hasConcluded = true
            self.setCartOperationName = setCartOperationName?.lowercased()

            let pending = self.pendingCalls
            self.pendingCalls = [:]

            guard let key = self.setCartOperationName, let call = pending[key] else { return }
            self.apply(name: call.name, body: call.body, callNumber: call.number)
        }
    }

    func reset() {
        counterLock.lock()
        let boundary = lastCallNumber
        counterLock.unlock()

        queue.async {
            self.persistenceStorage.cart = nil
            self.pendingCalls = [:]
            self.setCartOperationName = nil
            self.hasConcluded = false
            self.resetBoundary = boundary
            self.lastWrittenNumber = boundary
        }
    }

    func currentCartJSON() -> String {
        queue.sync { persistenceStorage.cart ?? Self.emptyCart }
    }
}

private extension CartService {

    func apply(name: String, body: String, callNumber: Int) {
        guard callNumber >= lastWrittenNumber else { return }

        guard let cart = Self.cartItems(from: body) else {
            Logger.common(message: "[Cart] Operation '\(name)' has no productList array, the cart is unchanged",
                          level: .error,
                          category: .inAppMessages)
            return
        }

        guard let data = try? JSONSerialization.data(withJSONObject: cart, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        persistenceStorage.cart = json
        lastWrittenNumber = callNumber

        Logger.common(message: "[Cart] Stored \(cart.count) item(s)", level: .info, category: .inAppMessages)

        broadcast(json)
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

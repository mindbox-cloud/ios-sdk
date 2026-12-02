//
//  PushDeliveryConfirmationRegistry.swift
//  MindboxNotifications
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation

final class PushDeliveryConfirmationRegistry: @unchecked Sendable {

    static let shared = PushDeliveryConfirmationRegistry()
    static let defaultCapacity = 100

    private let capacity: Int
    private let lock = NSLock()
    private var tasks: [String: Task<Void, Never>] = [:]
    private var order: [String] = []

    init(capacity: Int = PushDeliveryConfirmationRegistry.defaultCapacity) {
        self.capacity = capacity
    }

    func task(for key: String, start: () -> Task<Void, Never>) -> Task<Void, Never> {
        lock.lock()
        defer { lock.unlock() }

        if let known = tasks[key] {
            return known
        }

        let task = start()
        tasks[key] = task
        order.append(key)
        while order.count > capacity {
            tasks.removeValue(forKey: order.removeFirst())
        }
        return task
    }
}

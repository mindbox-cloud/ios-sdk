//
//  DatabaseRepositoryProtocol.swift
//  Mindbox
//
//  Created by Sergei Semko on 9/23/25.
//  Copyright © 2025 Mindbox. All rights reserved.
//

import Foundation

protocol DatabaseRepositoryProtocol: AnyObject {
    var limit: Int { get }
    var lifeLimitDate: Date? { get }
    var deprecatedLimit: Int { get }
    var onObjectsDidChange: (() -> Void)? { get set }

    func create(event: Event) throws
    func readEvent(by transactionId: String) throws -> Event?
    func update(event: Event) throws
    func delete(event: Event) throws

    func query(fetchLimit: Int, retryDeadline: TimeInterval) throws -> [Event]
    func storedTransactionIds(among transactionIds: Set<String>) throws -> Set<String>
    func removeDeprecatedEventsIfNeeded() throws
    func countDeprecatedEvents() throws -> Int
    func erase(createdBefore time: DispatchTime, orOfTypes types: [Event.Operation]) throws
    
    @discardableResult
    func countEvents() throws -> Int
}

extension DatabaseRepositoryProtocol {
    func query(fetchLimit: Int) throws -> [Event] {
        try query(fetchLimit: fetchLimit, retryDeadline: Constants.Database.retryDeadline)
    }

    func storedTransactionIds(among transactionIds: Set<String>) throws -> Set<String> {
        try transactionIds.filter { try readEvent(by: $0) != nil }
    }
}

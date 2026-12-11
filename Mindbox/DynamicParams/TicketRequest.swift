//
//  TicketRequest.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation

/// A closure the host app gives to the SDK at initialization to supply an authentication ticket.
///
/// The SDK calls it off the main thread, once per ticket request. Answer exactly once with `request.resolve(_:)`.
public typealias TicketProvider = @Sendable (_ request: TicketRequest) -> Void

/// A single request for an authentication ticket, handed to the `TicketProvider`.
public final class TicketRequest: @unchecked Sendable {
    private let onResolve: (String?) -> Void

    init(onResolve: @escaping (String?) -> Void) {
        self.onResolve = onResolve
    }

    /// Answers the request. May be called from any thread.
    ///
    /// - Parameter ticket: The ticket. `nil` or an empty string means "no ticket".
    /// - Note: Only the first answer counts. A late or repeated answer is ignored.
    public func resolve(_ ticket: String?) {
        onResolve(ticket)
    }
}

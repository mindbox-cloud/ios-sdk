//
//  InappShowWarning.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 21.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation

struct InappShowWarning: Encodable, Equatable {
    enum Reason: String, Encodable {
        case ticketProviderFailed = "ticket_provider_failed"
        case ticketProviderTimeout = "ticket_provider_timeout"
    }

    let reason: Reason
    let details: String?

    private enum CodingKeys: String, CodingKey {
        case reason
        case details
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reason, forKey: .reason)
        try container.encode(details, forKey: .details)
    }
}

extension InappShowWarning {
    static func warnings(for outcome: TicketOutcome) -> [InappShowWarning] {
        switch outcome {
        case .providerFailed(let errorType):
            return [InappShowWarning(reason: .ticketProviderFailed, details: errorType)]
        case .timedOut:
            return [InappShowWarning(reason: .ticketProviderTimeout, details: nil)]
        case .ticket, .noTicket, .noProvider:
            return []
        }
    }
}

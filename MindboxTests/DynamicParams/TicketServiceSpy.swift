//
//  TicketServiceSpy.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
@testable import Mindbox

final class TicketServiceSpy: TicketServiceProtocol {

    private let lock = NSLock()
    private var recordedTimeouts: [TimeInterval] = []
    private var completions: [(TicketOutcome) -> Void] = []

    var timeouts: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTimeouts
    }

    func setProvider(_ provider: @escaping TicketProvider) {}

    func requestTicket(timeout: TimeInterval, completion: @escaping (TicketOutcome) -> Void) {
        lock.lock()
        recordedTimeouts.append(timeout)
        completions.append(completion)
        lock.unlock()
    }

    func answerAll(with outcome: TicketOutcome) {
        lock.lock()
        let pending = completions
        completions = []
        lock.unlock()
        pending.forEach { $0(outcome) }
    }
}

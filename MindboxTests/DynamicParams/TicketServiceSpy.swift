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
    private var completions: [(TicketOutcome, TimeInterval) -> Void] = []
    private var cancellations = 0

    var timeouts: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTimeouts
    }

    func setProvider(_ provider: @escaping TicketProvider) {}

    var cancelledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancellations
    }

    @discardableResult
    func requestTicket(timeout: TimeInterval,
                       completion: @escaping (TicketOutcome, _ appReturnWait: TimeInterval) -> Void) -> TicketRequestCancellation {
        lock.lock()
        recordedTimeouts.append(timeout)
        completions.append(completion)
        lock.unlock()
        return TicketRequestCancellation { [self] in
            lock.lock()
            cancellations += 1
            lock.unlock()
        }
    }

    func answerAll(with outcome: TicketOutcome, appReturnWait: TimeInterval = 0) {
        lock.lock()
        let pending = completions
        completions = []
        lock.unlock()
        pending.forEach { $0(outcome, appReturnWait) }
    }
}

extension TicketServiceProtocol {
    @discardableResult
    func requestTicket(timeout: TimeInterval, completion: @escaping (TicketOutcome) -> Void) -> TicketRequestCancellation {
        requestTicket(timeout: timeout) { outcome, _ in completion(outcome) }
    }
}

extension InappMapperProtocol {
    func selectInappForPlace(_ place: String,
                             trigger: ApplicationEvent?,
                             _ candidates: ConfigCandidates,
                             _ completion: @escaping (EmbeddedPlaceSelection) -> Void) {
        selectInappForPlace(place, trigger: trigger, candidates) { selection, _ in completion(selection) }
    }
}

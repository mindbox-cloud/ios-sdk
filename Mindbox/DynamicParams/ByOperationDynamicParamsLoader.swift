//
//  ByOperationDynamicParamsLoader.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 23.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import MindboxLogger

final class ByOperationDynamicParamsLoader: DynamicParamsLoader {

    private enum Constants {
        static let customer = "customer"
        static let ticket = "authenticationTicket"
        static let status = "status"
        static let success = "Success"
        static let statusLengthLimit = 64
    }

    private let strategy: DynamicParamsLoadingStrategy.ByOperation
    private let ticketService: TicketServiceProtocol
    private let eventRepository: EventRepository
    private let operationTimeout: TimeInterval
    private let queue = DispatchQueue(label: "com.Mindbox.byOperationDynamicParams", qos: .userInitiated)
    private var completion: ((DynamicParamsLoadResult) -> Void)?
    private var ticketRequest: TicketRequestCancellation?
    private var warnings: [InappShowWarning] = []
    @Locked private(set) var appReturnWait: TimeInterval = 0

    init(strategy: DynamicParamsLoadingStrategy.ByOperation,
         ticketService: TicketServiceProtocol,
         eventRepository: EventRepository,
         operationTimeout: TimeInterval = 3) {
        self.strategy = strategy
        self.ticketService = ticketService
        self.eventRepository = eventRepository
        self.operationTimeout = operationTimeout
    }

    func load(completion: @escaping (DynamicParamsLoadResult) -> Void) {
        queue.sync {
            self.completion = completion
            guard strategy.ticket.required else {
                sendOperation(ticket: nil)
                return
            }

            ticketRequest = ticketService.requestTicket(timeout: strategy.ticket.timeout) { [weak self] outcome, appReturnWait in
                self?.queue.async {
                    self?.appReturnWait = appReturnWait
                    self?.handle(outcome)
                }
            }
        }
    }

    func cancel() {
        queue.async { [self] in
            completion = nil
            ticketRequest?.cancel()
            ticketRequest = nil
        }
    }

    private func handle(_ outcome: TicketOutcome) {
        guard ticketRequest != nil else { return }

        ticketRequest = nil
        warnings = InappShowWarning.warnings(for: outcome)
        sendOperation(ticket: outcome.ticket)
    }

    private func sendOperation(ticket: String?) {
        let payload = BodyEncoder(encodable: body(with: ticket)).body
        var event = Event(type: .syncEvent, body: BodyEncoder(encodable: CustomEvent(name: strategy.operation, payload: payload)).body)
        event.isConfidential = true
        eventRepository.sendRaw(event: event) { [weak self] result in
            self?.queue.async { self?.handle(result) }
        }
        queue.asyncAfter(deadline: .now() + operationTimeout) { [weak self] in
            guard let self else { return }
            finish(failure(.network, "did not answer within \(Int(operationTimeout * 1000)) ms"))
        }
    }

    private func body(with ticket: String?) -> [String: JSONValue] {
        guard let ticket else { return strategy.body }

        var customer: [String: JSONValue] = [:]
        if case .object(let fields)? = strategy.body[Constants.customer] {
            customer = fields
        }
        customer[Constants.ticket] = .string(ticket)

        var body = strategy.body
        body[Constants.customer] = .object(customer)
        return body
    }

    private func handle(_ result: Result<Data, MindboxError>) {
        guard completion != nil else { return }

        switch result {
        case .success(let data):
            finish(params(from: data))
        case .failure(let error):
            finish(failure(error.isInternal ? .content : .network, "failed: \(error.briefDescription)"))
        }
    }

    private func finish(_ result: DynamicParamsLoadResult) {
        guard let completion else { return }

        self.completion = nil
        switch result {
        case .success(let params, _):
            Logger.common(message: "[DynamicParams] Operation \(strategy.operation) returned dynamic params: \(params.keys.sorted())",
                          category: .webViewInAppMessages)
        case .failure(let failure):
            Logger.common(message: "[DynamicParams] Loading failed: \(failure.details)",
                          level: .error, category: .webViewInAppMessages)
        }
        completion(result)
    }

    private func failure(_ kind: DynamicParamsLoadFailure.Kind, _ reason: String) -> DynamicParamsLoadResult {
        .failure(DynamicParamsLoadFailure(kind: kind, details: "Operation \(strategy.operation) \(reason)"))
    }
}

// MARK: - Answer

private extension ByOperationDynamicParamsLoader {

    func params(from data: Data) -> DynamicParamsLoadResult {
        guard case .object(let answer)? = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return failure(.content, "answered with something other than a JSON object")
        }

        guard answer[Constants.status] == .string(Constants.success) else {
            return failure(.content, "answered with status \(statusText(of: answer))")
        }

        for (path, expected) in strategy.successCondition.sorted(by: { $0.key < $1.key })
        where !isMet(expected, by: answer.value(at: path)) {
            return failure(.content, "answer does not meet the success condition: \(path) is not \(jsonText(of: expected))")
        }

        var params: [String: JSONValue] = [:]
        for (name, path) in strategy.params.sorted(by: { $0.key < $1.key }) {
            guard let value = answer.value(at: path), !isEmpty(value) else {
                return failure(.content, "answer has no value at \(path) for param \(name)")
            }
            params[name] = value
        }
        return .success(params, warnings: warnings)
    }

    func statusText(of answer: [String: JSONValue]) -> String {
        guard case .string(let status)? = answer[Constants.status] else { return "null" }
        return String(status.prefix(Constants.statusLengthLimit))
    }

    func jsonText(of value: JSONValue) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "null" }
        return String(bytes: data, encoding: .utf8) ?? "null"
    }

    func isMet(_ expected: JSONValue, by actual: JSONValue?) -> Bool {
        switch (expected, actual ?? .null) {
        case (.int(let expected), .double(let actual)):
            return Double(expected) == actual
        case (.double(let expected), .int(let actual)):
            return expected == Double(actual)
        case (let expected, let actual):
            return expected == actual
        }
    }

    func isEmpty(_ value: JSONValue) -> Bool {
        switch value {
        case .null: return true
        case .string(let text): return text.isBlank
        case .array(let items): return items.isEmpty
        case .object(let fields): return fields.isEmpty
        case .int, .double, .bool: return false
        }
    }
}

private extension TicketOutcome {
    var ticket: String? {
        guard case .ticket(let ticket) = self else { return nil }
        return ticket
    }
}

private extension MindboxError {

    var isInternal: Bool {
        guard case .internalError = self else { return false }
        return true
    }

    var briefDescription: String {
        switch self {
        case .validationError: return "ValidationError"
        case .protocolError(let error): return "ProtocolError, statusCode=\(error.httpStatusCode)"
        case .serverError(let error): return "ServerError, statusCode=\(error.httpStatusCode)"
        case .internalError: return "InternalError"
        case .invalidResponse: return "InvalidResponse"
        case .connectionError: return "ConnectionError"
        case .unknown: return "Unknown"
        }
    }
}

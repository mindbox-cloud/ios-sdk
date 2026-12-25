//
//  DynamicParamsLoadingStrategy.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation

enum DynamicParamsLoadingStrategy: Decodable, Equatable {
    struct Ticket: Equatable {
        let required: Bool
        let timeout: TimeInterval
    }

    struct ByUrl: Equatable {
        let url: URL
        let params: [String: String]
    }

    struct ByOperation: Equatable {
        let ticket: Ticket
        let operation: String
        let body: [String: JSONValue]
        let successCondition: [String: JSONValue]
        let params: [String: String]
    }

    case byOperation(ByOperation)
    case byUrl(ByUrl)

    var byOperation: ByOperation? {
        guard case .byOperation(let byOperation) = self else { return nil }
        return byOperation
    }

    var byUrl: ByUrl? {
        guard case .byUrl(let byUrl) = self else { return nil }
        return byUrl
    }

    private enum Failure {
        static let notAnObject = "dynamicParamsLoadingStrategy is not an object"
        static let unknownType = "dynamicParamsLoadingStrategy has unknown $type"
        static let ticket = "dynamicParamsLoadingStrategy.ticket is missing or is not an object"
        static let required = "dynamicParamsLoadingStrategy.ticket.required is missing or is not a boolean"
        static let timeout = "dynamicParamsLoadingStrategy.ticket.timeout is missing or is not a positive TimeSpan"
        static let url = "dynamicParamsLoadingStrategy.url is missing or is not an absolute http(s) URL"
        static let params = "dynamicParamsLoadingStrategy.params is missing, is empty or has an empty or non-string key or value"
        static let operation = "dynamicParamsLoadingStrategy.operation is missing or is blank"
        static let body = "dynamicParamsLoadingStrategy.body is missing or is not an object"
        static let successCondition = "dynamicParamsLoadingStrategy.successCondition is missing, is not an object or has a blank path"
        static let paths = "dynamicParamsLoadingStrategy.params is missing, is empty or has a blank or non-string name or path"
    }

    private enum Keys: String, CodingKey {
        case type = "$type"
        case ticket
        case required
        case timeout
        case url
        case params
        case operation
        case body
        case successCondition
    }

    private static let byOperationType = "ByOperationLoadingStrategy"
    private static let byUrlType = "ByUrlLoadingStrategy"

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: Keys.self) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.notAnObject)
        }

        guard let type = try? container.decode(String.self, forKey: .type) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.unknownType)
        }

        switch type {
        case Self.byOperationType:
            self = .byOperation(try Self.decodeByOperation(from: container))
        case Self.byUrlType:
            self = .byUrl(try Self.decodeByUrl(from: container))
        default:
            throw DynamicParamsLoadingStrategyError(reason: Failure.unknownType)
        }
    }

    private static func decodeByOperation(from container: KeyedDecodingContainer<Keys>) throws -> ByOperation {
        guard let operation = try? container.decode(String.self, forKey: .operation), !operation.isBlank else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.operation)
        }

        guard let body = try? container.decode([String: JSONValue].self, forKey: .body) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.body)
        }

        guard let successCondition = try? container.decode([String: JSONValue].self, forKey: .successCondition),
              !successCondition.keys.contains(where: \.isBlank) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.successCondition)
        }

        guard let params = try? container.decode([String: String].self, forKey: .params),
              !params.isEmpty,
              !params.contains(where: { $0.key.isBlank || $0.value.isBlank }) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.paths)
        }

        return ByOperation(ticket: try decodeTicket(from: container),
                           operation: operation,
                           body: body,
                           successCondition: successCondition,
                           params: params)
    }

    private static func decodeTicket(from container: KeyedDecodingContainer<Keys>) throws -> Ticket {
        guard let ticket = try? container.nestedContainer(keyedBy: Keys.self, forKey: .ticket) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.ticket)
        }

        guard let required = try? ticket.decode(Bool.self, forKey: .required) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.required)
        }

        guard let text = try? ticket.decode(String.self, forKey: .timeout),
              let millis = try? text.parseTimeSpanToMillis(),
              millis > 0 else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.timeout)
        }

        return Ticket(required: required, timeout: TimeInterval(millis) / 1000)
    }

    private static func decodeByUrl(from container: KeyedDecodingContainer<Keys>) throws -> ByUrl {
        guard let text = try? container.decode(String.self, forKey: .url),
              let url = URL(string: text),
              url.absoluteString == text,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.url)
        }

        guard let params = try? container.decode([String: String].self, forKey: .params),
              !params.isEmpty,
              params.allSatisfy({ !$0.key.isEmpty && !$0.value.isEmpty }) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.params)
        }

        return ByUrl(url: url, params: params)
    }
}

struct DynamicParamsLoadingStrategyError: Error, Equatable {
    let reason: String
}

extension MindboxFormVariant {
    var dynamicParamsLoadingStrategy: DynamicParamsLoadingStrategy? {
        let layers: [ContentBackgroundLayer]
        switch self {
        case .modal(let variant): layers = variant.content.background.layers
        case .snackbar(let variant): layers = variant.content.background.layers
        case .embedded(let variant): layers = variant.content.background.layers
        case .unknown: return nil
        }

        for case .webview(let layer) in layers {
            if let strategy = layer.dynamicParamsLoadingStrategy {
                return strategy
            }
        }

        return nil
    }
}

//
//  DynamicParamsLoadingStrategy.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation

struct DynamicParamsLoadingStrategy: Decodable, Equatable {
    struct Ticket: Equatable {
        let required: Bool
        let timeout: TimeInterval
    }

    let ticket: Ticket

    private enum Failure {
        static let notAnObject = "dynamicParamsLoadingStrategy is not an object"
        static let unknownType = "dynamicParamsLoadingStrategy has unknown $type"
        static let ticket = "dynamicParamsLoadingStrategy.ticket is missing or is not an object"
        static let required = "dynamicParamsLoadingStrategy.ticket.required is missing or is not a boolean"
        static let timeout = "dynamicParamsLoadingStrategy.ticket.timeout is missing or is not a positive TimeSpan"
    }

    private enum Keys: String, CodingKey {
        case type = "$type"
        case ticket
        case required
        case timeout
    }

    private static let supportedType = "ByOperationLoadingStrategy"

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: Keys.self) else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.notAnObject)
        }

        guard let type = try? container.decode(String.self, forKey: .type), type == Self.supportedType else {
            throw DynamicParamsLoadingStrategyError(reason: Failure.unknownType)
        }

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

        self.ticket = Ticket(required: required, timeout: TimeInterval(millis) / 1000)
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

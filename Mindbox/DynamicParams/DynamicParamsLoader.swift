//
//  DynamicParamsLoader.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 17.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation

struct DynamicParamsLoadFailure: Error, Equatable {

    enum Kind: Equatable {
        case network
        case content
    }

    let kind: Kind
    let details: String
}

enum DynamicParamsLoadResult: Equatable {
    case success([String: JSONValue], warnings: [InappShowWarning] = [])
    case failure(DynamicParamsLoadFailure)
}

protocol DynamicParamsLoader: AnyObject {
    var appReturnWait: TimeInterval { get }
    func load(completion: @escaping (DynamicParamsLoadResult) -> Void)
    func cancel()
}

extension DynamicParamsLoader {
    var appReturnWait: TimeInterval { 0 }
}

extension [String: JSONValue] {
    func value(at path: String) -> JSONValue? {
        var current = JSONValue.object(self)
        for key in path.split(separator: ".", omittingEmptySubsequences: false) {
            guard case .object(let fields) = current, let next = fields[String(key)] else { return nil }
            current = next
        }
        return current
    }
}

extension String {
    var isBlank: Bool {
        allSatisfy(\.isWhitespace)
    }
}

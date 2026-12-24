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

typealias DynamicParamsLoadResult = Result<[String: JSONValue], DynamicParamsLoadFailure>

protocol DynamicParamsLoader: AnyObject {
    func load(completion: @escaping (DynamicParamsLoadResult) -> Void)
    func cancel()
}

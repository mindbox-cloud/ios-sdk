//
//  DynamicParamsLoader.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 17.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation

struct DynamicParamsLoadFailure: Error, Equatable {
    let details: String
}

typealias DynamicParamsLoadResult = Result<[String: JSONValue], DynamicParamsLoadFailure>

protocol DynamicParamsLoader: AnyObject {
    func load(completion: @escaping (DynamicParamsLoadResult) -> Void)
    func cancel()
}

//
//  TakeOverNetwork.swift
//  IntegrationTestsSetup
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation

extension URLProtocol {
    static func takeOverNetwork() {
        registerClass(self)
        for name in ["defaultSessionConfiguration", "ephemeralSessionConfiguration"] {
            let selector = NSSelectorFromString(name)
            guard let getter = class_getClassMethod(URLSessionConfiguration.self, selector) else {
                fatalError("URLSessionConfiguration has no \(name)")
            }
            typealias Getter = @convention(c) (AnyObject, Selector) -> URLSessionConfiguration
            let original = unsafeBitCast(method_getImplementation(getter), to: Getter.self)
            let replacement: @convention(block) (AnyObject) -> URLSessionConfiguration = { owner in
                let configuration = original(owner, selector)
                configuration.protocolClasses = [self]
                return configuration
            }
            method_setImplementation(getter, imp_implementationWithBlock(replacement))
        }
    }
}

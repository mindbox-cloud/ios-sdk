//
//  AdvertisingIdentifier.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation

enum AdvertisingIdentifier {
    static let ofThePhone = UUID(uuid: (0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6, 0x4A, 0x1B, 0x8C, 0x2D, 0x3E, 0x4F, 0x5A, 0x6B, 0x7C, 0x8D))
    static let renewed = UUID(uuid: (0x1F, 0x2E, 0x3D, 0x4C, 0x5B, 0x6A, 0x47, 0x98, 0xA7, 0xB6, 0xC5, 0xD4, 0xE3, 0xF2, 0x01, 0x10))
    static let withoutConsent = UUID(uuid: UUID_NULL)
}

extension Server {
    var advertisingIdentifiers: [String] {
        operations.compactMap { operation in
            guard let ids = operation.body["ids"] as? [[String: String]] else { return nil }
            let values = ids.map { "\($0["type"] ?? "") \($0["value"] ?? "")" }
            return "\(operation.url.host ?? ""): \(values.isEmpty ? "none" : values.joined(separator: ", "))"
        }
    }
}

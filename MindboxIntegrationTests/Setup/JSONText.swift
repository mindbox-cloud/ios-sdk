//
//  JSONText.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation

enum JSONText {
    static func of(_ json: String) -> String {
        of(Data(json.utf8), uuidsHidden: false)
    }

    static func of(_ data: Data, uuidsHidden: Bool) -> String {
        guard let parsed = try? JSONSerialization.jsonObject(with: data),
              let sorted = try? JSONSerialization.data(
                withJSONObject: uuidsHidden ? hidingUUIDs(in: parsed) : parsed,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else {
            return "Not a JSON: \(String(decoding: data, as: UTF8.self))"
        }
        return String(decoding: sorted, as: UTF8.self)
    }

    private static func hidingUUIDs(in value: Any) -> Any {
        switch value {
        case let object as [String: Any]: object.mapValues(hidingUUIDs)
        case let array as [Any]: array.map(hidingUUIDs)
        case let text as String where UUID(uuidString: text) != nil: "<UUID>"
        default: value
        }
    }
}

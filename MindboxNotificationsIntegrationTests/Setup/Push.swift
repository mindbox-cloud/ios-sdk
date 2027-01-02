//
//  Push.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import UserNotifications
import MindboxNotifications

struct Push {
    static let picturePath = "/picture.png"
    static let deliveredPath = "/mp/t/delivered/3f2a9c1e7b4d4e8a9c215d6e7f809a1b/2.qMjTNn8hlmWKRxOeZc3kLA"

    let userInfo: [AnyHashable: Any]
    let request: UNNotificationRequest

    init(_ json: String) throws {
        userInfo = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [AnyHashable: Any])
        let aps = try #require(userInfo["aps"] as? [String: Any])
        let alert = try #require(aps["alert"] as? [String: String])
        let content = UNMutableNotificationContent()
        content.title = try #require(alert["title"])
        content.body = try #require(alert["body"])
        content.userInfo = userInfo
        request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    }

    static func withPicture(from server: PushServer) throws -> Push {
        try Push("""
        {
          "aps": {"alert": {"title": "Sale", "body": "Up to 50%"}, "sound": "default", "mutable-content": 1, "content-available": 0},
          "clickUrl": "https://example.com/sale",
          "imageUrl": "https://\(server.host)\(picturePath)",
          "buttons": [],
          "uniqueKey": "dc546afd-3e95-467d-bb1d-fcc56754b74b"
        }
        """)
    }

    static func withDeliveredUrl(to server: PushServer) throws -> Push {
        try Push("""
        {
          "aps": {"alert": {"title": "Your code", "body": "1234"}, "sound": "default", "mutable-content": 1, "content-available": 0},
          "clickUrl": "https://example.com",
          "buttons": [],
          "uniqueKey": "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b",
          "callbacks": {"deliveredUrl": "https://\(server.host)\(deliveredPath)"}
        }
        """)
    }
}

extension Push {
    static func inOldFormat(from server: PushServer) throws -> Push {
        try Push("""
        {
          "aps": {
            "alert": {"title": "Sale", "body": "Up to 50%"}, "sound": "default", "mutable-content": 1, "content-available": 0,
            "clickUrl": "https://example.com/sale",
            "imageUrl": "https://\(server.host)\(picturePath)",
            "payload": "kind=promo",
            "buttons": [{"text": "To the cart", "url": "https://example.com/cart", "uniqueKey": "9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a"}],
            "uniqueKey": "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b",
            "callbacks": {"deliveredUrl": "https://\(server.host)\(deliveredPath)"}
          }
        }
        """)
    }

    enum Format {
        case current
        case old
    }

    static func withButtons(from server: PushServer, in format: Format) throws -> Push {
        let alert = """
        "alert": {"title": "Sale", "body": "Up to 50%"}, "sound": "default", "mutable-content": 1, "content-available": 0
        """
        let fields = """
        "clickUrl": "https://example.com/sale",
        "imageUrl": "https://\(server.host)\(picturePath)",
        "buttons": [
          {"text": "To the cart", "url": "https://example.com/cart", "uniqueKey": "9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a"},
          {"text": "All sales", "url": "https://example.com/sales", "uniqueKey": "0c8d1f3e-52a7-4b19-8f6d-7e94b2a1c35f"}
        ],
        "uniqueKey": "dc546afd-3e95-467d-bb1d-fcc56754b74b"
        """
        switch format {
        case .current: return try Push("{\"aps\": {\(alert)}, \(fields)}")
        case .old: return try Push("{\"aps\": {\(alert), \(fields)}}")
        }
    }

    static func ofAnotherService() throws -> Push {
        try Push("""
        {
          "aps": {"alert": {"title": "New message", "body": "Hello"}, "mutable-content": 1},
          "gcm.message_id": "1798842027275",
          "google.c.a.e": "1"
        }
        """)
    }
}

struct ShownPush: Sendable {
    let title: String
    let body: String
    let category: String
    let pictures: [Data?]

    init(_ content: UNNotificationContent) {
        title = content.title
        body = content.body
        category = content.categoryIdentifier
        pictures = content.attachments.map { FileManager.default.contents(atPath: $0.url.path) }
    }
}

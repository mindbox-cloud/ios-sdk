//
//  PushDeliveryConfirmationTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: the address of the request", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmationTests {

    @Test("The request adds only the milliseconds since the push came, the rest of the address stays as it was", arguments: [
        ("https://mbx.ru/d", 1.234, "https://mbx.ru/d?dateTimeOffset=1234"),
        ("HTTPS://mbx.ru/d", 1, "HTTPS://mbx.ru/d?dateTimeOffset=1000"),
        ("https://mbx.ru/d", -5, "https://mbx.ru/d?dateTimeOffset=0"),
        ("https://mbx.ru/d?id=42&hash=a%2Bb%3D&name=%D1%8F", 0.5, "https://mbx.ru/d?id=42&hash=a%2Bb%3D&name=%D1%8F&dateTimeOffset=500"),
        ("https://mbx.ru/d?dateTimeOffset=5&sig=1", 0.5, "https://mbx.ru/d?sig=1&dateTimeOffset=500"),
        ("https://mbx.ru/d?dateTimeOffset&dateTimeOffsetX=1&dateTimeOffset=5#news", 0.5, "https://mbx.ru/d?dateTimeOffsetX=1&dateTimeOffset=500#news")
    ])
    func requestAddress(delivered: String, seconds: TimeInterval, expected: String) throws {
        let receivedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let confirmation = try #require(PushDeliveryConfirmation(deliveredUrl: delivered, receivedAt: receivedAt))

        let request = confirmation.request(sentAt: receivedAt.addingTimeInterval(seconds), headers: [:])

        #expect(request.url?.absoluteString == expected)
    }

    @Test("An address that is not https with a host is not confirmed", arguments: [
        "", "https://", "https:///delivered", "http://mbx.ru/d", "ftp://mbx.ru/d", "mbx.ru/d", "https://exa mple.com/d"
    ])
    func addressIsNotConfirmed(delivered: String) {
        #expect(PushDeliveryConfirmation(deliveredUrl: delivered) == nil)
    }

    @Test("In a push extension the SDK speaks for the app around it")
    func extensionFindsItsApp() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: folder) }
        let app = try bundle(at: folder.appendingPathComponent("Shop.app"), identifier: "com.example.shop")
        let service = try bundle(at: app.bundleURL.appendingPathComponent("PlugIns/Push.appex"), identifier: "com.example.shop.push")

        #expect(PushDeliveryConfirmationHeaders.hostApplicationBundle(main: service).bundleIdentifier == "com.example.shop")
        #expect(PushDeliveryConfirmationHeaders.hostApplicationBundle(main: app).bundleIdentifier == "com.example.shop")
    }

    private func bundle(at url: URL, identifier: String) throws -> Bundle {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
        try info.write(to: url.appendingPathComponent("Info.plist"))
        return try #require(Bundle(url: url))
    }
}

//
//  MBConfigurationTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("Settings of the app", .tags(.mbConfiguration))
struct MBConfigurationTests {
    @Test("Settings that cannot work are refused", arguments: [
        ("", "api.mindbox.ru", nil),
        ("app-IOS", "", nil),
        ("app-IOS", "api mindbox ru", nil),
        ("app-IOS", "api.mindbox.ru/api/v2", nil),
        ("app-IOS", "api.mindbox.ru", "not a host with spaces"),
        ("app-IOS", "api.mindbox.ru", "example.com/api?x=1"),
        ("app-IOS", "api.mindbox.ru", "example.com//api"),
        ("app-IOS", "api.mindbox.ru", "example.com/a%zz"),
        ("app-IOS", "api.mindbox.ru", "example.com/a%")
    ] as [(String, String, String?)])
    func wrongSettingsAreRefused(endpoint: String, domain: String, operationsDomain: String?) {
        #expect(throws: MindboxError.self) {
            try MBConfiguration(endpoint: endpoint, domain: domain, operationsDomain: operationsDomain)
        }
    }

    @Test("An address is taken with a scheme and a slash at the end, the one of operations with a path too", arguments: [
        ("https://api.mindbox.ru", nil, nil),
        ("http://proxy.example.com", "", nil),
        ("api.mindbox.ru/", "anonymizer.example.com/", "anonymizer.example.com/"),
        ("api.mindbox.ru", "http://anonymizer.example.com", "http://anonymizer.example.com"),
        ("api.mindbox.ru", "https://example.com/api/mindbox-regular", "https://example.com/api/mindbox-regular"),
        ("api.mindbox.ru", "example.com/api/v2", "example.com/api/v2"),
        ("api.mindbox.ru", "example.com/a%20b", "example.com/a%20b")
    ] as [(String, String?, String?)])
    func addressesAreTaken(domain: String, operationsDomain: String?, kept: String?) throws {
        let settings = try MBConfiguration(endpoint: "app-IOS", domain: domain, operationsDomain: operationsDomain)

        #expect(settings.domain == domain)
        #expect(settings.operationsDomain == kept)
    }

    @Test("An app can keep its settings in a plist, except the framework, which only a wrapper names", .tags(.decoding))
    func settingsAreReadFromPlist() throws {
        let settings = try MBConfiguration(plistName: "TestConfig2")

        #expect(settings.endpoint == "app-with-hub-IOS")
        #expect(settings.domain == "api.mindbox.ru")
        #expect(settings.operationsDomain == "anonymizer.example.com")
        #expect(settings.previousInstallationId == "20000000-0000-0000-0000-000000000000")
        #expect(settings.previousDeviceUUID == "00000000-0000-0000-0000-000000000002")
        #expect(settings.integrationFramework == nil)
    }

    @Test("A plist that is missing or has no endpoint is refused", .tags(.decoding), arguments: ["definitely-does-not-exist", "TestConfig_Invalid_1"])
    func wrongPlistIsRefused(name: String) {
        #expect(throws: MindboxError.self) { try MBConfiguration(plistName: name) }
    }

    @Test("Settings stored by a version that knew neither a domain of operations nor a framework are read", .tags(.decoding))
    func settingsOfAnEarlierVersionAreRead() throws {
        let stored = Data(#"{"endpoint":"app-IOS","domain":"api.mindbox.ru","subscribeCustomerIfCreated":false,"shouldCreateCustomer":true,"uuidDebugEnabled":true}"#.utf8)

        let settings = try JSONDecoder().decode(MBConfiguration.self, from: stored)

        #expect(settings.endpoint == "app-IOS")
        #expect(settings.domain == "api.mindbox.ru")
        #expect(settings.operationsDomain == nil)
        #expect(settings.integrationFramework == nil)
    }
}

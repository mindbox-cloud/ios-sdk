//
//  TrackingHostResolverTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("The host that gets the advertising id", .tags(.trackingIds))
struct TrackingHostResolverTests {

    @Test("The tracking host is made of the main one, and the advertising id goes there only when the app lists that very host", arguments: [
        ("api.mindbox.ru", ["api-tracking.mindbox.ru"], .available("api-tracking.mindbox.ru")),
        ("API.Mindbox.ru", ["api-tracking.mindbox.ru"], .available("api-tracking.mindbox.ru")),
        ("api-staging.mindbox.ru", ["api-tracking-staging.mindbox.ru"], .available("api-tracking-staging.mindbox.ru")),
        ("api.example.com", ["api-tracking.example.com"], .available("api-tracking.example.com")),
        ("api.mindbox.ru", ["api-tracking-staging.mindbox.ru"], .notDeclared("api-tracking.mindbox.ru")),
        ("api.mindbox.ru", [], .notDeclared("api-tracking.mindbox.ru")),
        ("api.mindbox.ru", ["mindbox.ru"], .notDeclared("api-tracking.mindbox.ru")),
        ("mobile-sdk-test.mindbox.ru", ["api-tracking.mindbox.ru"], .notDerivable(mainHost: "mobile-sdk-test.mindbox.ru")),
        (nil, ["api-tracking.mindbox.ru"], .notInitialized)
    ] as [(String?, Set<String>, TrackingHostResolution)])
    func trackingHostIsMadeOfTheMainOne(domain: String?, declared: Set<String>, expected: TrackingHostResolution) throws {
        #expect(try Self.resolver(domain: domain, declared: declared).resolution == expected)
    }

    @Test("There is no tracking host when operations have an address of their own", arguments: [
        ("proxy.client.ru", nil), (nil, "proxy.client.ru")
    ] as [(String?, String?)])
    func operationsOfTheirOwnAddressLeaveNoTrackingHost(fromInit: String?, fromConfig: String?) throws {
        let resolver = try Self.resolver(operationsDomain: fromInit, operationsDomainFromConfig: fromConfig)

        #expect(resolver.resolution == .operationsDomain("proxy.client.ru"))
    }

    @Test("An app that lists the main host or its parent as a tracking one is told so once", arguments: [
        ("api.mindbox.ru", 1), ("mindbox.ru", 1), ("i.mindbox.ru", 0), ("api-tracking.mindbox.ru", 0)
    ])
    func mainHostListedAsTrackingIsReportedOnce(declared: String, expected: Int) throws {
        var reports: [String] = []
        let resolver = try Self.resolver(declared: [declared]) { reports.append($0) }

        resolver.reportIfMainHostIsDeclaredAsTracking()
        resolver.reportIfMainHostIsDeclaredAsTracking()

        #expect(reports.count == expected)
        #expect(reports.allSatisfy { $0.contains("lists \(declared),") })
    }

    @Test("The hosts an app lists count only when its privacy manifest says that it tracks", arguments: [
        ("<key>NSPrivacyTracking</key><true/>", ["api-tracking.mindbox.ru", "api-tracking-staging.mindbox.ru"]),
        ("<key>NSPrivacyTracking</key><false/>", []),
        ("", [])
    ] as [(String, Set<String>)])
    func manifestListsTheHosts(tracking: String, expected: Set<String>) {
        let manifest = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>\(tracking)<key>NSPrivacyTrackingDomains</key><array>
        <string>API-Tracking.Mindbox.ru</string><string>api-tracking-staging.mindbox.ru</string>
        </array></dict></plist>
        """.utf8)

        #expect(TrackingHostResolver.declaredTrackingDomains(manifest: manifest) == expected)
    }

    @Test("An app without a privacy manifest, or with a broken one, lists no hosts")
    func noManifestListsNothing() {
        #expect(TrackingHostResolver.declaredTrackingDomains(in: Bundle(for: MockPersistenceStorage.self)) == [])
        #expect(TrackingHostResolver.declaredTrackingDomains(manifest: Data("not a plist".utf8)) == [])
    }

    private static func resolver(
        domain: String? = "api.mindbox.ru",
        operationsDomain: String? = nil,
        operationsDomainFromConfig: String? = nil,
        declared: Set<String> = ["api-tracking.mindbox.ru"],
        misconfigurationHandler: @escaping (String) -> Void = { Issue.record("Unexpected report: \($0)") }
    ) throws -> TrackingHostResolver {
        let storage = MockPersistenceStorage()
        storage.configuration = try domain.map { try MBConfiguration(endpoint: "e", domain: $0, operationsDomain: operationsDomain) }
        storage.operationsDomainFromConfig = operationsDomainFromConfig
        return TrackingHostResolver(persistenceStorage: storage, declaredTrackingDomains: declared, misconfigurationHandler: misconfigurationHandler)
    }
}

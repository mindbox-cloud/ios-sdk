//
//  OperationsURLRoutingTests.swift
//  MindboxTests
//
//  Created by Sergei Semko on 4/27/26.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Operations URL routing", .tags(.operationsRouting, .customOperation))
struct OperationsURLRoutingTests {

    private let domain = "api.mindbox.ru"
    private let opsHost = "anonymizer-api-regular.client.ru"
    private let trackingHost = "api-tracking.mindbox.ru"

    // MARK: - Address of a request

    @Test("Operations, visits and logs go to the address of operations, and to the usual one when the app has set none", arguments: [
        (Event.Operation.installed, "/v3/operations/async"),
        (.customEvent, "/v3/operations/async"),
        (.trackVisit, "/v1.1/customer/mobile-track-visit"),
        (.syncEvent, "/v3/operations/sync"),
        (.sdkLogs, "/v3/operations/async")
    ])
    func operationsHaveTheirOwnAddress(type: Event.Operation, path: String) throws {
        let route = EventRoute(Self.makeEventWrapper(type, bodyJSON: #"{"name":"X","payload":"{}"}"#))

        let withOwnAddress = try URLRequestBuilder(domain: domain, operationsDomain: opsHost).asURLRequest(route: route).url
        let withTheUsualOne = try URLRequestBuilder(domain: domain).asURLRequest(route: route).url

        #expect(withOwnAddress?.host == opsHost)
        #expect(withTheUsualOne?.host == domain)
        #expect(withOwnAddress?.path == path)
    }

    @Test("The region of the phone is asked at the usual address, whatever address the operations have", arguments: [
        nil, "anonymizer.client.ru", "https://api.client.ru/api/mindbox"
    ])
    func regionIsAskedAtTheUsualAddress(operationsDomain: String?) throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: operationsDomain)

        let url = try #require(builder.asURLRequest(route: FetchInAppGeoRoute()).url)

        #expect(Self.withoutQuery(url) == "https://api.mindbox.ru/geo")
    }

    @Test("An address is used as the app wrote it: https unless it says http, one slash, its own path first", arguments: [
        ("api.mindbox.ru", nil, "https://api.mindbox.ru/v3/operations/async"),
        ("https://api.mindbox.ru", nil, "https://api.mindbox.ru/v3/operations/async"),
        ("http://proxy.example.com", nil, "http://proxy.example.com/v3/operations/async"),
        ("api.mindbox.ru/", nil, "https://api.mindbox.ru/v3/operations/async"),
        ("api.mindbox.ru", "anonymizer.client.ru", "https://anonymizer.client.ru/v3/operations/async"),
        ("api.mindbox.ru", "https://anonymizer.client.ru", "https://anonymizer.client.ru/v3/operations/async"),
        ("api.mindbox.ru", "http://staging.client.ru", "http://staging.client.ru/v3/operations/async"),
        ("api.mindbox.ru", "https://anonymizer.client.ru/", "https://anonymizer.client.ru/v3/operations/async"),
        ("api.mindbox.ru", "https://api.client.ru/api/mindbox", "https://api.client.ru/api/mindbox/v3/operations/async"),
        ("api.mindbox.ru", "client.ru/api/v2", "https://client.ru/api/v2/v3/operations/async"),
        ("api.mindbox.ru", "client.ru/api/v2/", "https://client.ru/api/v2/v3/operations/async")
    ] as [(String, String?, String)])
    func addressIsUsedAsWritten(domain: String, operationsDomain: String?, expected: String) throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: operationsDomain)

        let url = try #require(builder.asURLRequest(route: EventRoute(Self.makeEventWrapper(.installed))).url)

        #expect(Self.withoutQuery(url) == expected)
    }

    @Test("Fails fast when base URL is unparseable (no silent relative-URL request)")
    func failsFastOnUnparseableBaseURL() {
        let builder = URLRequestBuilder(domain: "bad host with spaces")
        let wrapper = Self.makeEventWrapper(.installed)

        #expect(throws: URLError.self) {
            _ = try builder.asURLRequest(route: EventRoute(wrapper))
        }
    }

    // MARK: - Rollback signals from JSON config

    @Test("Settings decodes explicit null as rollback signal", .tags(.decoding))
    func settingsDecodesNullOperationsAsRollback() throws {
        let json = """
        { "settings": { "baseAddresses": { "operations": null } } }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(ConfigResponse.self, from: json)
        #expect(response.settings?.baseAddresses != nil)
        #expect(response.settings?.baseAddresses?.operations == nil)
    }

    @Test("Settings decodes empty string as rollback signal", .tags(.decoding))
    func settingsDecodesEmptyOperationsAsRollback() throws {
        let json = """
        { "settings": { "baseAddresses": { "operations": "" } } }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(ConfigResponse.self, from: json)
        #expect(response.settings?.baseAddresses?.operations == "")
    }

    // MARK: - Which address of operations wins

    @Test("The address of operations from the config wins over the one the app gave, and an empty one counts as none", arguments: [
        ("json.example.ru", "init.example.ru", "json.example.ru"),
        (nil, "init.example.ru", "init.example.ru"),
        ("", "init.example.ru", "init.example.ru"),
        (nil, "", nil),
        (nil, nil, nil)
    ] as [(String?, String?, String?)])
    func addressFromTheConfigWins(fromConfig: String?, fromApp: String?, expected: String?) {
        #expect(MBNetworkFetcher.resolveOperationsDomain(fromConfigJSON: fromConfig, fromInit: fromApp) == expected)
    }

    @Test("The address of operations from the config is saved in one form, dropped when the config has none, and left alone when it is broken", arguments: [
        ("x.ru", nil, .save("https://x.ru")),
        ("new.ru", "https://old.ru", .save("https://new.ru")),
        ("  new.ru  ", "https://old.ru", .save("https://new.ru")),
        ("x.ru", "x.ru", .save("https://x.ru")),
        ("https://x.ru/", nil, .save("https://x.ru")),
        ("http://x.ru/", nil, .save("http://x.ru")),
        ("x.ru/api/v2", nil, .save("https://x.ru/api/v2")),
        ("https://x.ru/api/v2/", nil, .save("https://x.ru/api/v2")),
        ("x.ru/a%20b", nil, .save("https://x.ru/a%20b")),
        ("https://x.ru", "https://x.ru", .keep),
        ("x.ru", "https://x.ru", .keep),
        ("  x.ru  ", "https://x.ru", .keep),
        ("https://x.ru/", "https://x.ru", .keep),
        ("x.ru/api/v2/", "https://x.ru/api/v2", .keep),
        (nil, nil, .keep),
        ("", nil, .keep),
        ("   ", nil, .keep),
        (nil, "https://old.ru", .clear),
        ("", "https://old.ru", .clear),
        ("\t\n  ", "https://old.ru", .clear),
        ("host with spaces", "https://good.ru", .rejected("host with spaces")),
        ("x.ru/api?x=1", "https://good.ru", .rejected("x.ru/api?x=1")),
        ("x.ru//api", "https://good.ru", .rejected("x.ru//api")),
        ("x.ru/a%zz", "https://good.ru", .rejected("x.ru/a%zz")),
        ("x.ru/a%", "https://good.ru", .rejected("x.ru/a%"))
    ] as [(String?, String?, OperationsDomainConfigPolicy.Action)])
    func addressFromTheConfigIsSavedInOneForm(fromConfig: String?, stored: String?, expected: OperationsDomainConfigPolicy.Action) {
        #expect(OperationsDomainConfigPolicy.action(for: fromConfig, currentlyStored: stored) == expected)
    }

    // MARK: - Persistence lifecycle

    @Test("softReset preserves operationsDomainFromConfig (no PD leak on migration reset)")
    func softResetPreservesOperationsDomain() {
        let storage = MockPersistenceStorage()
        storage.operationsDomainFromConfig = "cached-anonymizer.ru"
        storage.configDownloadDate = Date()

        storage.softReset()

        #expect(storage.operationsDomainFromConfig == "cached-anonymizer.ru")
        #expect(storage.configDownloadDate == nil)
    }

    // MARK: - trackVisit body

    @Test("A trackVisit body gains the endpointId and keeps its fields", .tags(.trackVisit))
    func trackVisitBodyGainsTheEndpointId() throws {
        let wrapper = Self.makeEventWrapper(.trackVisit, bodyJSON: #"{"source":"link"}"#)

        let json = try Self.json(EventRoute(wrapper).body)

        #expect(json["endpointId"] as? String == "test-endpoint")
        #expect(json["source"] as? String == "link")
    }

    // MARK: - Tracking ids

    @Test("An async event carrying tracking ids goes to the tracking host; an empty list and no attachment stay on the operations host", .tags(.trackingIds))
    func idsCarryingEventGoesToTrackingHost() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: opsHost)
        let granted = Self.makeEventWrapper(.trackingIdsUpdated, trackingIds: Self.makeAttachment())
        let revoked = Self.makeEventWrapper(.trackingIdsUpdated, trackingIds: .cleared)
        let withoutAttachment = Self.makeEventWrapper(.trackingIdsUpdated)

        #expect(EventRoute(granted).baseURLKind == .tracking(trackingHost))
        #expect(try builder.asURLRequest(route: EventRoute(granted)).url?.host == trackingHost)
        #expect(try builder.asURLRequest(route: EventRoute(revoked)).url?.host == opsHost)
        #expect(try builder.asURLRequest(route: EventRoute(withoutAttachment)).url?.host == opsHost)

        let withoutOperationsDomain = URLRequestBuilder(domain: domain)
        #expect(try withoutOperationsDomain.asURLRequest(route: EventRoute(revoked)).url?.host == domain)
    }

    @Test("The tracking ids queue type is sent as MobilePush.ApplicationInfoUpdated", .tags(.trackingIds))
    func trackingIdsQueueTypeIsSentAsInfoUpdated() throws {
        let builder = URLRequestBuilder(domain: domain)
        let granted = Self.makeEventWrapper(.trackingIdsUpdated, trackingIds: Self.makeAttachment())

        let url = try #require(builder.asURLRequest(route: EventRoute(granted)).url)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "operation" }?.value == "MobilePush.ApplicationInfoUpdated")
    }

    @Test("Body gains the ids array and keeps the InfoUpdated fields; no attachment leaves the body untouched", .tags(.trackingIds))
    func bodyGainsTheIdsArray() throws {
        let bodyJSON = #"{"token":"t","isNotificationsEnabled":true,"version":3,"instanceId":"i"}"#
        let id = UUID().uuidString
        let granted = Self.makeEventWrapper(.trackingIdsUpdated, bodyJSON: bodyJSON, trackingIds: Self.makeAttachment(id))
        let revoked = Self.makeEventWrapper(.trackingIdsUpdated, bodyJSON: bodyJSON, trackingIds: .cleared)
        let withoutAttachment = Self.makeEventWrapper(.trackingIdsUpdated, bodyJSON: bodyJSON)

        let grantedJSON = try Self.json(EventRoute(granted).body)
        #expect(grantedJSON["ids"] as? [[String: String]] == [["type": "apple", "value": id]])
        #expect(grantedJSON["version"] as? Int == 3)
        #expect(grantedJSON["token"] as? String == "t")
        #expect(grantedJSON["isNotificationsEnabled"] as? Bool == true)
        #expect(grantedJSON["instanceId"] as? String == "i")

        #expect(try Self.json(EventRoute(revoked).body)["ids"] as? [[String: String]] == [])
        #expect(EventRoute(withoutAttachment).body == Data(bodyJSON.utf8))
    }

    @Test("The log body carries the masked value, the request body the real one", .tags(.trackingIds))
    func logBodyCarriesTheMaskedValue() throws {
        let id = UUID().uuidString
        let attachment = Self.makeAttachment(id)
        let masked = try #require(attachment.ids.first?.maskedValue)
        let route = EventRoute(Self.makeEventWrapper(.trackingIdsUpdated, trackingIds: attachment))

        let bodyData = try #require(route.body)
        let logBodyData = try #require(route.loggableBody(from: bodyData))
        let body = try #require(String(data: bodyData, encoding: .utf8))
        let logBody = try #require(String(data: logBodyData, encoding: .utf8))
        #expect(body.contains(id))
        #expect(!body.contains(masked))
        #expect(logBody.contains(masked))
        #expect(!logBody.contains(id))

        let plain = EventRoute(Self.makeEventWrapper(.infoUpdated, bodyJSON: #"{"token":"t"}"#))
        #expect(plain.loggableBody(from: plain.body) == plain.body)
    }

    @Test("The SDK logs export logs its UTF-8 byte count in place of its body, so the log never copies itself; the request sends the whole body")
    func sdkLogsLogBodyIsTheByteCount() throws {
        let bodyJSON = #"{"requestId":"r","content":["строка"]}"#
        let route = EventRoute(Self.makeEventWrapper(.sdkLogs, bodyJSON: bodyJSON))

        let bodyData = try #require(route.body)
        #expect(bodyData == Data(bodyJSON.utf8))
        #expect(route.loggableBody(from: bodyData) == Data("<SDK logs body: 44 bytes, not logged>".utf8))
        #expect(route.loggableBody(from: nil) == nil)
    }

    // MARK: - Helpers

    private static func makeEventWrapper(
        _ type: Event.Operation,
        bodyJSON: String = "{}",
        trackingIds: TrackingIdsAttachment? = nil
    ) -> EventWrapper {
        let event = Event(type: type, body: bodyJSON)
        return EventWrapper(event: event, endpoint: "test-endpoint", deviceUUID: "F47AC10B-58CC-4372-A567-0E02B2C3D479", trackingIds: trackingIds)
    }

    private static func makeAttachment(_ id: String = UUID().uuidString) -> TrackingIdsAttachment {
        .identifiers([TrackingId(type: TrackingId.appleType, value: id)], trackingHost: "api-tracking.mindbox.ru")
    }

    private static func withoutQuery(_ url: URL) -> String? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        return components?.string
    }

    private static func json(_ body: Data?) throws -> [String: Any] {
        let data = try #require(body)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

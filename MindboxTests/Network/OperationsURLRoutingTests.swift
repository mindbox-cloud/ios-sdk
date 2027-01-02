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

    // MARK: - URLRequestBuilder host resolution

    @Test("Event routes use operationsDomain when configured")
    func eventRoutesUseOperationsDomain() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: opsHost)
        let wrapper = Self.makeEventWrapper(.installed)
        let customWrapper = Self.makeEventWrapper(.customEvent, bodyJSON: #"{"name":"X","payload":"{}"}"#)
        let trackVisitWrapper = Self.makeEventWrapper(.trackVisit)

        #expect(try builder.asURLRequest(route: EventRoute(wrapper)).url?.host == opsHost)
        #expect(try builder.asURLRequest(route: EventRoute(customWrapper)).url?.host == opsHost)
        #expect(try builder.asURLRequest(route: EventRoute(trackVisitWrapper)).url?.host == opsHost)

        let syncWrapper = Self.makeEventWrapper(.syncEvent, bodyJSON: #"{"name":"X","payload":"{}"}"#)
        #expect(try builder.asURLRequest(route: EventRoute(syncWrapper)).url?.host == opsHost)

        let logsWrapper = Self.makeEventWrapper(.sdkLogs)
        #expect(try builder.asURLRequest(route: EventRoute(logsWrapper)).url?.host == opsHost)
    }

    @Test("Config and geo routes always use domain")
    func domainRoutesIgnoreOperationsDomain() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: opsHost)

        let geoURL = try builder.asURLRequest(route: FetchInAppGeoRoute()).url
        #expect(geoURL?.host == domain)
        #expect(geoURL?.path == "/geo")
    }

    @Test("No operationsDomain → all routes fall back to domain (backwards compatibility)")
    func noOperationsDomainFallsBackToDomain() throws {
        let builder = URLRequestBuilder(domain: domain)
        let wrapper = Self.makeEventWrapper(.installed)
        let trackVisitWrapper = Self.makeEventWrapper(.trackVisit)
        let logsWrapper = Self.makeEventWrapper(.sdkLogs)

        #expect(try builder.asURLRequest(route: EventRoute(wrapper)).url?.host == domain)
        #expect(try builder.asURLRequest(route: EventRoute(trackVisitWrapper)).url?.host == domain)
        #expect(try builder.asURLRequest(route: EventRoute(logsWrapper)).url?.host == domain)
        #expect(try builder.asURLRequest(route: FetchInAppGeoRoute()).url?.host == domain)
    }

    @Test("Path and query parameters survive host swap")
    func pathAndQueryUnchangedOnHostSwap() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: opsHost)
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.path == "/v3/operations/async")
        #expect(url?.query?.contains("operation=MobilePush.ApplicationInstalled") == true)
        #expect(url?.query?.contains("endpointId=test-endpoint") == true)
    }

    // MARK: - Scheme handling (host-with-scheme passthrough)

    @Test("Bare host gets default https:// scheme")
    func bareHostUsesHttps() throws {
        let builder = URLRequestBuilder(domain: "api.mindbox.ru")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "api.mindbox.ru")
    }

    @Test("Explicit https:// in domain is preserved")
    func explicitHttpsPreserved() throws {
        let builder = URLRequestBuilder(domain: "https://api.mindbox.ru")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "api.mindbox.ru")
    }

    @Test("Explicit http:// in domain is preserved (proxy/staging case)")
    func explicitHttpPreserved() throws {
        let builder = URLRequestBuilder(domain: "http://proxy.example.com")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "http")
        #expect(url?.host == "proxy.example.com")
    }

    @Test("Bare operationsDomain gets default https:// scheme")
    func bareOperationsDomainUsesHttps() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "anonymizer.client.ru")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "anonymizer.client.ru")
    }

    @Test("Explicit https:// in operationsDomain is preserved")
    func explicitHttpsInOperationsDomainPreserved() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "https://anonymizer.client.ru")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "anonymizer.client.ru")
    }

    @Test("Explicit http:// in operationsDomain is preserved (proxy/staging case)")
    func explicitHttpInOperationsDomainPreserved() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "http://anonymizer-staging.client.ru")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "http")
        #expect(url?.host == "anonymizer-staging.client.ru")
    }

    @Test("Trailing slash in domain is stripped before path append")
    func trailingSlashInDomainStripped() throws {
        let builder = URLRequestBuilder(domain: "api.mindbox.ru/")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.path == "/v3/operations/async")
        #expect(url?.host == "api.mindbox.ru")
    }

    @Test("Trailing slash in operationsDomain is stripped before path append")
    func trailingSlashInOperationsDomainStripped() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "https://anonymizer.client.ru/")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "anonymizer.client.ru")
        #expect(url?.path == "/v3/operations/async")
    }

    @Test("Canonical form stored by policy routes correctly end-to-end")
    func canonicalStoredFormRoutesCorrectly() throws {
        let canonical = "https://anonymizer-api-regular.client.ru"
        let builder = URLRequestBuilder(domain: domain, operationsDomain: canonical)
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "anonymizer-api-regular.client.ru")
        #expect(url?.path == "/v3/operations/async")
    }

    // MARK: - Path prefix in operationsDomain

    @Test("operationsDomain with path prefix appends operation endpoint after the prefix")
    func pathPrefixAppendsEndpointAfterPrefix() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "https://api-v2.letu.ru/api/mindbox-regular")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "api-v2.letu.ru")
        #expect(url?.path == "/api/mindbox-regular/v3/operations/async")
    }

    @Test("Sync operations route keeps the path prefix")
    func pathPrefixKeptOnSyncRoute() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "https://api-v2.letu.ru/api/mindbox-regular")
        let syncWrapper = Self.makeEventWrapper(.syncEvent, bodyJSON: #"{"name":"X","payload":"{}"}"#)

        let url = try builder.asURLRequest(route: EventRoute(syncWrapper)).url
        #expect(url?.path == "/api/mindbox-regular/v3/operations/sync")
    }

    @Test("Bare host with path prefix gets default https:// and keeps the prefix")
    func barePathPrefixUsesHttps() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "domain.com/api/v2")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.scheme == "https")
        #expect(url?.host == "domain.com")
        #expect(url?.path == "/api/v2/v3/operations/async")
    }

    @Test("Trailing slash after path prefix does not produce a double slash")
    func trailingSlashAfterPathPrefixStripped() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "domain.com/api/v2/")
        let wrapper = Self.makeEventWrapper(.installed)

        let url = try builder.asURLRequest(route: EventRoute(wrapper)).url
        #expect(url?.path == "/api/v2/v3/operations/async")
    }

    @Test("Config and geo routes are unaffected by operations path prefix")
    func domainRoutesUnaffectedByPathPrefix() throws {
        let builder = URLRequestBuilder(domain: domain, operationsDomain: "https://api-v2.letu.ru/api/mindbox-regular")

        let geoURL = try builder.asURLRequest(route: FetchInAppGeoRoute()).url
        #expect(geoURL?.host == domain)
        #expect(geoURL?.path == "/geo")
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

    // MARK: - Priority resolution (MBNetworkFetcher)

    @Test("Priority — JSON wins when both JSON and init are set")
    func priorityJSONWinsOverInit() {
        let resolved = MBNetworkFetcher.resolveOperationsDomain(
            fromConfigJSON: "json.example.ru",
            fromInit: "init.example.ru"
        )
        #expect(resolved == "json.example.ru")
    }

    @Test("Priority — init used when JSON has nothing")
    func priorityInitUsedWhenJSONMissing() {
        let resolved = MBNetworkFetcher.resolveOperationsDomain(
            fromConfigJSON: nil,
            fromInit: "init.example.ru"
        )
        #expect(resolved == "init.example.ru")
    }

    @Test("Priority — returns nil (→ domain fallback) when neither set")
    func priorityNilWhenNeitherSet() {
        let resolved = MBNetworkFetcher.resolveOperationsDomain(
            fromConfigJSON: nil,
            fromInit: nil
        )
        #expect(resolved == nil)
    }

    @Test("Priority — empty-string JSON treated as no value, falls through to init")
    func priorityEmptyStringJSONFallsThrough() {
        let resolved = MBNetworkFetcher.resolveOperationsDomain(
            fromConfigJSON: "",
            fromInit: "init.example.ru"
        )
        #expect(resolved == "init.example.ru")
    }

    @Test("Priority — empty-string init also treated as no value")
    func priorityEmptyStringInitFallsThrough() {
        let resolved = MBNetworkFetcher.resolveOperationsDomain(
            fromConfigJSON: nil,
            fromInit: ""
        )
        #expect(resolved == nil)
    }

    // MARK: - OperationsDomainConfigPolicy (decides save / clear / keep from JSON)

    @Test("Policy — saves a new valid value when storage is empty")
    func policySavesNewValueFromEmpty() {
        #expect(OperationsDomainConfigPolicy.action(for: "x.ru", currentlyStored: nil) == .save("https://x.ru"))
    }

    @Test("Policy — saves when value changes")
    func policySavesOnChange() {
        #expect(OperationsDomainConfigPolicy.action(for: "new.ru", currentlyStored: "https://old.ru") == .save("https://new.ru"))
    }

    @Test("Policy — keeps when incoming value equals stored")
    func policyKeepsOnIdenticalValue() {
        #expect(OperationsDomainConfigPolicy.action(for: "https://x.ru", currentlyStored: "https://x.ru") == .keep)
    }

    @Test("Policy — clears on null/missing config when something is stored (rollback)")
    func policyClearsOnNullWhenStored() {
        #expect(OperationsDomainConfigPolicy.action(for: nil, currentlyStored: "https://old.ru") == .clear)
    }

    @Test("Policy — clears on empty string when something is stored (rollback)")
    func policyClearsOnEmptyWhenStored() {
        #expect(OperationsDomainConfigPolicy.action(for: "", currentlyStored: "https://old.ru") == .clear)
    }

    @Test("Policy — clears on whitespace-only string when something is stored (Android parity)")
    func policyClearsOnWhitespaceWhenStored() {
        #expect(OperationsDomainConfigPolicy.action(for: "            ", currentlyStored: "https://old.ru") == .clear)
        #expect(OperationsDomainConfigPolicy.action(for: "\t\n  ", currentlyStored: "https://old.ru") == .clear)
    }

    @Test("Policy — no-ops when nothing stored and nothing came")
    func policyKeepsOnNothingToChange() {
        #expect(OperationsDomainConfigPolicy.action(for: nil, currentlyStored: nil) == .keep)
        #expect(OperationsDomainConfigPolicy.action(for: "", currentlyStored: nil) == .keep)
        #expect(OperationsDomainConfigPolicy.action(for: "   ", currentlyStored: nil) == .keep)
    }

    @Test("Policy — trims surrounding whitespace before evaluating value")
    func policyTrimsSurroundingWhitespace() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "  anonymizer.client.ru  ", currentlyStored: "https://anonymizer.client.ru")
                == .keep
        )
        #expect(
            OperationsDomainConfigPolicy.action(for: "  new.client.ru  ", currentlyStored: "https://old.ru")
                == .save("https://new.client.ru")
        )
        #expect(
            OperationsDomainConfigPolicy.action(for: "  valid.host.ru  ", currentlyStored: nil)
                == .save("https://valid.host.ru")
        )
    }

    @Test("Policy — rejects format-broken incoming value (previous kept intact)")
    func policyRejectsInvalidFormat() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "host with spaces", currentlyStored: "https://good.ru")
                == .rejected("host with spaces")
        )
    }

    @Test("Policy — does NOT spuriously reject when canonical form matches stored (legacy raw)")
    func policyDoesNotRejectOnLegacyRawMatch() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "x.ru", currentlyStored: "https://x.ru")
                == .keep
        )
    }

    @Test("Policy — normalizes scheme + trailing slash to canonical form")
    func policyNormalizesSchemeAndTrailingSlash() {
        #expect(
            OperationsDomainConfigPolicy.action(
                for: "https://anonymizer-api-regular.client.ru/",
                currentlyStored: nil
            ) == .save("https://anonymizer-api-regular.client.ru")
        )
    }

    @Test("Policy — preserves http scheme from config (does not force https)")
    func policyPreservesHttpScheme() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "http://x.ru/", currentlyStored: nil)
                == .save("http://x.ru")
        )
    }

    @Test("Policy — keeps when canonical form equals stored despite raw differences")
    func policyKeepsWhenCanonicalFormMatches() {
        #expect(
            OperationsDomainConfigPolicy.action(
                for: "https://x.ru/",
                currentlyStored: "https://x.ru"
            ) == .keep
        )
    }

    @Test("Policy — upgrade path: legacy bare-host stored value re-saves once as canonical")
    func policyUpgradesLegacyStoredValue() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "x.ru", currentlyStored: "x.ru")
                == .save("https://x.ru")
        )
    }

    @Test("Policy — saves value with path prefix in canonical form")
    func policySavesPathPrefixValue() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "api-v2.letu.ru/api/mindbox-regular", currentlyStored: nil)
                == .save("https://api-v2.letu.ru/api/mindbox-regular")
        )
    }

    @Test("Policy — normalizes trailing slash after path prefix")
    func policyNormalizesTrailingSlashAfterPathPrefix() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "https://x.ru/api/v2/", currentlyStored: nil)
                == .save("https://x.ru/api/v2")
        )
    }

    @Test("Policy — keeps when canonical path-prefix form equals stored")
    func policyKeepsOnMatchingPathPrefix() {
        #expect(
            OperationsDomainConfigPolicy.action(
                for: "x.ru/api/v2/",
                currentlyStored: "https://x.ru/api/v2"
            ) == .keep
        )
    }

    @Test("Policy — rejects path with query string")
    func policyRejectsPathWithQuery() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "x.ru/api?x=1", currentlyStored: "https://good.ru")
                == .rejected("x.ru/api?x=1")
        )
    }

    @Test("Policy — rejects empty path segment")
    func policyRejectsEmptyPathSegment() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "x.ru//api", currentlyStored: "https://good.ru")
                == .rejected("x.ru//api")
        )
    }

    @Test("Policy — accepts valid percent-encoded octet in path")
    func policyAcceptsValidPercentEncoding() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "x.ru/a%20b", currentlyStored: nil)
                == .save("https://x.ru/a%20b")
        )
    }

    @Test("Policy — rejects non-hex percent escape from config")
    func policyRejectsNonHexPercentEscape() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "x.ru/a%zz", currentlyStored: "https://good.ru")
                == .rejected("x.ru/a%zz")
        )
    }

    @Test("Policy — rejects dangling percent at end of path from config")
    func policyRejectsDanglingPercent() {
        #expect(
            OperationsDomainConfigPolicy.action(for: "x.ru/a%", currentlyStored: "https://good.ru")
                == .rejected("x.ru/a%")
        )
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

    @Test("reset clears operationsDomainFromConfig (test-only hard reset)")
    func hardResetClearsOperationsDomain() {
        let storage = MockPersistenceStorage()
        storage.operationsDomainFromConfig = "cached.ru"

        storage.reset()

        #expect(storage.operationsDomainFromConfig == nil)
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

    private static func json(_ body: Data?) throws -> [String: Any] {
        let data = try #require(body)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

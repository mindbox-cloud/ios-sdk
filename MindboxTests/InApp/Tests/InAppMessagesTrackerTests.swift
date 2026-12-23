//
//  InAppMessagesTrackerTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 01.07.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
@testable import Mindbox

@Suite("InAppMessagesTracker tags gating tests")
final class InAppMessagesTrackerTests {
    private struct DecodedBody: Decodable {
        let inappId: String
        let timeToDisplay: String?
        let tags: [String: String]?
    }

    private struct DecodedTargetingBatch: Decodable, Equatable {
        struct Targeting: Decodable, Equatable {
            let inappId: String
            let tags: [String: String]?
        }

        let targetings: [Targeting]
    }

    private let databaseRepository = InAppMessagesTrackerDatabaseRepositoryMock()
    private let featureToggleManager = FeatureToggleManager()
    private lazy var tracker = InAppMessagesTracker(databaseRepository: databaseRepository, featureToggleManager: featureToggleManager)

    private func decodedBody() -> DecodedBody? {
        guard let event = databaseRepository.createdEvents.first else { return nil }
        return BodyDecoder<DecodedBody>(decodable: event.body)?.body
    }

    private func decodedTargetingBatches() -> [DecodedTargetingBatch?] {
        databaseRepository.createdEvents.map { BodyDecoder<DecodedTargetingBatch>(decodable: $0.body)?.body }
    }

    private func targetedInapp(_ id: String, tags: [String: String]? = nil) -> InAppTransitionData {
        InAppTransitionData(inAppId: id, isPriority: false, delayTime: nil, content: .unknown, frequency: nil, tags: tags)
    }

    private func bodyKeys() -> Set<String>? {
        guard let event = databaseRepository.createdEvents.first,
              let data = event.body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return Set(object.keys)
    }

    @Test("trackView includes tags when the feature is enabled", .tags(.inAppTags))
    func trackViewIncludesTagsWhenEnabled() throws {
        try tracker.trackView(id: "inapp-1", timeToDisplay: "150", tags: ["templateType": "Popup"])
        #expect(decodedBody()?.tags == ["templateType": "Popup"])
    }

    @Test("trackView omits tags when the feature is disabled", .tags(.inAppTags))
    func trackViewOmitsTagsWhenDisabled() throws {
        applyTagsToggle(enabled: false)
        try tracker.trackView(id: "inapp-1", timeToDisplay: "150", tags: ["templateType": "Popup"])
        #expect(bodyKeys()?.contains("tags") == false)
    }

    @Test("trackClick includes tags when the feature is enabled", .tags(.inAppTags))
    func trackClickIncludesTagsWhenEnabled() throws {
        try tracker.trackClick(id: "inapp-2", tags: ["templateType": "Snackbar"])
        #expect(decodedBody()?.tags == ["templateType": "Snackbar"])
    }

    @Test("trackClick omits tags when the feature is disabled", .tags(.inAppTags))
    func trackClickOmitsTagsWhenDisabled() throws {
        applyTagsToggle(enabled: false)
        try tracker.trackClick(id: "inapp-2", tags: ["templateType": "Snackbar"])
        #expect(bodyKeys()?.contains("tags") == false)
    }

    @Test("trackTargeting includes the tags of each in-app when the feature is enabled", .tags(.inAppTags))
    func trackTargetingIncludesTagsWhenEnabled() throws {
        try tracker.trackTargeting([targetedInapp("inapp-3", tags: ["templateType": "Modal"]), targetedInapp("inapp-4")])
        #expect(decodedTargetingBatches() == [
            .init(targetings: [.init(inappId: "inapp-3", tags: ["templateType": "Modal"]), .init(inappId: "inapp-4", tags: nil)])
        ])
    }

    @Test("trackTargeting omits the tags of each in-app when the feature is disabled", .tags(.inAppTags))
    func trackTargetingOmitsTagsWhenDisabled() throws {
        applyTagsToggle(enabled: false)
        try tracker.trackTargeting([
            targetedInapp("inapp-3", tags: ["templateType": "Modal"]),
            targetedInapp("inapp-4", tags: ["templateType": "Popup"])
        ])
        #expect(databaseRepository.createdEvents.map(\.body) == [#"{"targetings":[{"inappId":"inapp-3"},{"inappId":"inapp-4"}]}"#])
    }

    @Test("trackTargeting stores one Inapp.TargetingBatch operation for the whole list")
    func trackTargetingStoresOneOperation() throws {
        try tracker.trackTargeting([targetedInapp("inapp-3"), targetedInapp("inapp-4")])
        #expect(databaseRepository.createdEvents.map(\.type.rawValue) == ["Inapp.TargetingBatch"])
    }

    @Test("trackClick omits tags when nil tags are passed", .tags(.inAppTags))
    func trackClickOmitsNilTags() throws {
        try tracker.trackClick(id: "inapp-4", tags: nil)
        #expect(bodyKeys()?.contains("tags") == false)
    }

    private func applyTagsToggle(enabled: Bool) {
        featureToggleManager.applyFeatureToggles(
            Settings.FeatureToggles(shouldSendInAppShowError: nil, shouldSendInAppTags: enabled, shouldPrewarmInAppWebView: nil, shouldCacheInAppWebView: nil)
        )
    }
}

private final class InAppMessagesTrackerDatabaseRepositoryMock: DatabaseRepositoryProtocol {
    var limit: Int = 0
    var lifeLimitDate: Date?
    var deprecatedLimit: Int = 0
    var onObjectsDidChange: (() -> Void)?
    private(set) var createdEvents: [Event] = []

    func create(event: Event) throws {
        createdEvents.append(event)
    }

    func readEvent(by transactionId: String) throws -> Event? {
        createdEvents.first(where: { $0.transactionId == transactionId })
    }

    func update(event: Event) throws {}
    func delete(event: Event) throws {}
    func query(fetchLimit: Int, retryDeadline: TimeInterval) throws -> [Event] { [] }
    func removeDeprecatedEventsIfNeeded() throws {}
    func countDeprecatedEvents() throws -> Int { 0 }
    func erase() throws { createdEvents.removeAll() }
    func countEvents() throws -> Int { createdEvents.count }
}

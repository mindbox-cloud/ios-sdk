//
//  PushDeliveryConfirmationStoreTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import CryptoKit
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: the record on disk", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmationStoreTests {

    private let address = "https://api.mindbox.ru/delivered?id=42"

    private let defaultReceivedAt = Date(timeIntervalSince1970: 1_800_000_000.5)

    private func name(_ address: String, receivedAt: Date) -> String {
        let milliseconds = Int64((receivedAt.timeIntervalSince1970 * 1000).rounded())
        return SHA256.hash(data: Data("\(address)\n\(milliseconds)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var hash: String {
        name(address, receivedAt: defaultReceivedAt)
    }

    private func confirmation(
        address: String? = nil,
        receivedAt: Date = Date(timeIntervalSince1970: 1_800_000_000.5),
        requestIdentifier: String? = nil
    ) throws -> PushDeliveryConfirmation {
        PushDeliveryConfirmation(
            url: try #require(URL(string: address ?? self.address)),
            receivedAt: receivedAt,
            requestIdentifier: requestIdentifier
        )
    }

    private func jsonObject(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test("A new record is written as .pending and holds the URL, the receive time and the version")
    func savesPending() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmation = try confirmation()

        try store.save(confirmation)

        #expect(hash.count == 64)
        #expect(store.fileNames == ["\(hash).pending"])
        let json = try jsonObject(at: store.fileURL(for: confirmation, state: .pending))
        #expect(json.count == 3)
        #expect(json["version"] as? Int == 1)
        #expect(json["url"] as? String == address)
        #expect(json["receivedAt"] as? Int64 == 1_800_000_000_500)
        #expect(json["lastStatusCode"] == nil)
        #expect(json["lastAttemptAt"] == nil)
    }

    @Test("One push is one record however many times it is saved, and the name is the hash of the URL and the receive time")
    func onePushOneRecord() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmation = try confirmation()

        try store.save(confirmation)
        try store.save(confirmation)

        #expect(store.fileNames == ["\(hash).pending"])
        #expect(store.directory.lastPathComponent != "MindboxPushDeliveryConfirmations")
        #expect(PushDeliveryConfirmationRecord.directoryName == "MindboxPushDeliveryConfirmations")
    }

    @Test("The same URL with two receive times is two records, and one is untouched by saving, releasing and removing the other")
    func sameUrlTwoPushes() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let earlier = try confirmation(receivedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let later = try confirmation(receivedAt: Date(timeIntervalSince1970: 1_800_000_001))
        try store.save(earlier)
        let earlierBytes = try Data(contentsOf: store.fileURL(for: earlier, state: .pending))

        try store.save(later)
        #expect(store.fileNames.count == 2)
        try store.release(later, lastStatusCode: 500, lastAttemptAt: Date(timeIntervalSince1970: 1_800_000_004))
        #expect(store.fileNames.sorted() == [
            store.fileURL(for: earlier, state: .pending).lastPathComponent,
            store.fileURL(for: later, state: .released).lastPathComponent
        ].sorted())
        store.remove(later)

        #expect(store.fileNames == [store.fileURL(for: earlier, state: .pending).lastPathComponent])
        #expect(try Data(contentsOf: store.fileURL(for: earlier, state: .pending)) == earlierBytes)
        #expect(store.fileURL(for: earlier, state: .pending).deletingPathExtension() != store.fileURL(for: later, state: .pending).deletingPathExtension())
    }

    @Test("The same URL and receive time with two request identifiers is two records, and one is untouched by releasing and removing the other")
    func sameUrlSameTimeTwoRequests() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let first = try confirmation(requestIdentifier: "first")
        let second = try confirmation(requestIdentifier: "second")

        try store.save(first)
        try store.save(second)
        #expect(store.fileNames.count == 2)
        try store.release(first, lastStatusCode: 500, lastAttemptAt: Date(timeIntervalSince1970: 1_800_000_004))
        store.remove(second)

        #expect(store.fileNames == [store.fileURL(for: first, state: .released).lastPathComponent])
    }

    @Test("The name of a record with a request identifier is the hash of the URL, the receive time and the identifier")
    func nameWithRequestIdentifier() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let expected = SHA256.hash(data: Data("\(address)\n1800000000500\npush-1".utf8)).map { String(format: "%02x", $0) }.joined()

        try store.save(try confirmation(requestIdentifier: "push-1"))

        #expect(store.fileNames == ["\(expected).pending"])
    }

    @Test("One confirmation saved, released and removed touches only its own file under one name")
    func oneConfirmationOneName() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let other = try confirmation(receivedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let confirmation = try confirmation()
        try store.save(other)
        let otherName = store.fileURL(for: other, state: .pending).lastPathComponent
        let stem = store.fileURL(for: confirmation, state: .pending).deletingPathExtension().lastPathComponent
        #expect(stem == hash)
        #expect(store.fileURL(for: confirmation, state: .released).deletingPathExtension().lastPathComponent == stem)

        try store.save(confirmation)
        #expect(store.fileNames.sorted() == [otherName, "\(stem).pending"].sorted())
        try store.release(confirmation, lastStatusCode: 500, lastAttemptAt: Date(timeIntervalSince1970: 1_800_000_004))
        #expect(store.fileNames.sorted() == [otherName, "\(stem).json"].sorted())
        store.remove(confirmation)

        #expect(store.fileNames == [otherName])
    }

    @Test("Releasing writes .json with the last answer and removes .pending")
    func releases() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmation = try confirmation()
        try store.save(confirmation)

        try store.release(confirmation, lastStatusCode: 429, lastAttemptAt: Date(timeIntervalSince1970: 1_800_000_003))

        #expect(store.fileNames == ["\(hash).json"])
        let json = try jsonObject(at: store.fileURL(for: confirmation, state: .released))
        #expect(json.count == 5)
        #expect(json["version"] as? Int == 1)
        #expect(json["url"] as? String == address)
        #expect(json["receivedAt"] as? Int64 == 1_800_000_000_500)
        #expect(json["lastStatusCode"] as? Int == 429)
        #expect(json["lastAttemptAt"] as? Int64 == 1_800_000_003_000)
    }

    @Test("Releasing without an answer leaves the status code out")
    func releasesWithoutStatus() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmation = try confirmation()
        try store.save(confirmation)

        try store.release(confirmation, lastStatusCode: nil, lastAttemptAt: Date(timeIntervalSince1970: 1_800_000_003))

        let json = try jsonObject(at: store.fileURL(for: confirmation, state: .released))
        #expect(json["lastStatusCode"] == nil)
        #expect(json["lastAttemptAt"] as? Int64 == 1_800_000_003_000)
    }

    @Test("Releasing a record that was never saved still writes .json")
    func releasesWithoutPending() throws {
        let store = PushDeliveryConfirmationStore.temporary()

        try store.release(try confirmation(), lastStatusCode: 500, lastAttemptAt: Date(timeIntervalSince1970: 1_800_000_003))

        #expect(store.fileNames == ["\(hash).json"])
    }

    @Test("Removing deletes the record in both states")
    func removesBothStates() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmation = try confirmation()
        try store.save(confirmation)
        try Data("{}".utf8).write(to: store.fileURL(for: confirmation, state: .released))
        #expect(store.fileNames.count == 2)

        store.remove(confirmation)

        #expect(store.fileNames.isEmpty)
    }

    @Test("Removing deletes only the record of that confirmation")
    func removesOneRecord() throws {
        let store = PushDeliveryConfirmationStore.temporary()
        let first = try confirmation(address: "https://one.mindbox.ru/delivered")
        let second = try confirmation(address: "https://two.mindbox.ru/delivered")
        try store.save(first)
        try store.save(second)

        store.remove(first)

        #expect(store.fileNames == [store.fileURL(for: second, state: .pending).lastPathComponent])
    }

    @Test("The success marker holds the time in milliseconds as text")
    func marksSuccess() throws {
        let store = PushDeliveryConfirmationStore.temporary()

        try store.markSuccess(at: Date(timeIntervalSince1970: 1_800_000_000.5))

        #expect(PushDeliveryConfirmationRecord.successMarkerName == "last-success")
        let text = try String(contentsOf: store.directory.appendingPathComponent("last-success"), encoding: .utf8)
        #expect(text == "1800000000500")
    }

    @Test("A later success replaces the marker")
    func marksSuccessAgain() throws {
        let store = PushDeliveryConfirmationStore.temporary()

        try store.markSuccess(at: Date(timeIntervalSince1970: 1_800_000_000))
        try store.markSuccess(at: Date(timeIntervalSince1970: 1_800_000_060))

        let text = try String(contentsOf: store.directory.appendingPathComponent("last-success"), encoding: .utf8)
        #expect(text == "1800000060000")
        #expect(store.fileNames == ["last-success"])
    }

    @Test("The file extensions of the two states are fixed")
    func stateExtensions() {
        #expect(PushDeliveryConfirmationRecord.pendingExtension == "pending")
        #expect(PushDeliveryConfirmationRecord.releasedExtension == "json")
    }
}

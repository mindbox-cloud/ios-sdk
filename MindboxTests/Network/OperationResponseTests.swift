//
//  OperationResponseTests.swift
//  MindboxTests
//
//  Created by Sergei Semko on 16.07.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@testable import Mindbox

@Suite("OperationResponse wire contract", .tags(.decoding, .customOperation))
struct OperationResponseTests {

    private static let responseJSON = Data("""
    {
        "status": "Success",
        "promoActions": [
            {
                "ids": { "externalId": "summer-sale" },
                "name": "Summer sale",
                "description": "10% off everything",
                "startDateTimeUtc": "2026-06-01T00:00:00Z",
                "endDateTimeUtc": "2026-08-31T23:59:59Z",
                "customFields": { "testCustomField": "value" },
                "limits": [
                    {
                        "type": "personalLimit",
                        "untilDateTimeUtc": "2026-08-31T23:59:59Z",
                        "amount": { "type": "absolute", "value": 3 },
                        "used": { "amount": 1 }
                    }
                ]
            },
            { "name": "Second action" }
        ],
        "promoCode": { "isUsed": false },
        "balances": [ { "total": 100, "available": 90 } ],
        "discountCards": [ { "ids": { "number": "1234" } } ]
    }
    """.utf8)

    private func decodeResponse() throws -> OperationResponse {
        try JSONDecoder().decode(OperationResponse.self, from: Self.responseJSON)
    }

    private func reEncodedDictionary(of response: OperationResponse) throws -> [String: Any] {
        let json = try #require(response.createJSON().data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
    }

    @Test("Promo actions are decoded from the plural promoActions wire key")
    func decodesPromoActionsFromPluralKey() throws {
        let response = try decodeResponse()

        let actions = try #require(response.promoAction,
                                   "the API sends promoActions (plural); the array must not be silently dropped")
        try #require(actions.count == 2)
        #expect(actions[0].name == "Summer sale")
        #expect(actions[0].description == "10% off everything")
        #expect(actions[0].ids?["externalId"] == "summer-sale")
        #expect(actions[0].startDateTimeUtc != nil)
        #expect(actions[0].endDateTimeUtc != nil)
        #expect(actions[0].limits?.count == 1)
        #expect(actions[1].name == "Second action")
    }

    @Test("createJSON re-encodes promo actions under the promoActions wire key")
    func createJSONKeepsPluralWireKey() throws {
        let response = try decodeResponse()

        let dict = try reEncodedDictionary(of: response)

        #expect(!dict.keys.contains("promoAction"),
                "the singular key never existed on the wire and must not leak into re-encoded JSON")
        let actions = try #require(dict["promoActions"] as? [[String: Any]])
        try #require(actions.count == 2)
        #expect(actions[0]["name"] as? String == "Summer sale")
        #expect(actions[1]["name"] as? String == "Second action")
    }

    @Test("createJSON keeps every other wire key unchanged")
    func createJSONKeepsOtherWireKeys() throws {
        let response = try decodeResponse()

        let dict = try reEncodedDictionary(of: response)

        #expect(Set(dict.keys) == ["status", "promoActions", "promoCode", "balances", "discountCards"])
    }

    @Test("An array productList re-encodes under the productList key")
    func productListArrayKeepsItsKey() throws {
        let response = try JSONDecoder().decode(
            OperationResponse.self,
            from: Data(#"{"status": "Success", "productList": [{"count": 2, "price": 100}]}"#.utf8))

        try #require(response.productList?.count == 1)
        let dict = try reEncodedDictionary(of: response)
        #expect((dict["productList"] as? [[String: Any]])?.count == 1)
        #expect(!dict.keys.contains("productListItems"))
    }

    @Test("An object productList keeps its legacy productListItems key in the bridge JSON")
    func productListObjectKeepsItemsKey() throws {
        let response = try JSONDecoder().decode(
            OperationResponse.self,
            from: Data(#"{"status": "Success", "productList": {"items": [{"priceForCustomer": 5}]}}"#.utf8))

        try #require(response.productListItems?.items?.count == 1)
        let dict = try reEncodedDictionary(of: response)
        #expect((dict["productListItems"] as? [String: Any]) != nil)
        #expect(!dict.keys.contains("productList"))
    }

    private static let productionShapedJSON = Data("""
    {
        "status": "Success",
        "promoActions": [
            {
                "ids": { "externalId": "promo-12345678" },
                "description": "First promo description",
                "endDateTime": "2026-12-31T21:00:00Z",
                "endDateTimeUtc": "2026-12-31T21:00:00Z",
                "name": "First promo",
                "startDateTime": "2026-01-02T03:04:05.256574Z",
                "startDateTimeUtc": "2026-01-02T03:04:05.256574Z",
                "timeZoneMode": "project",
                "limits": [
                    {
                        "type": "personalLimit",
                        "untilDateTimeUtc": "2026-11-30T21:00:00Z",
                        "amount": { "type": "a kind of the next year", "value": 3 },
                        "used": { "amount": 1 }
                    }
                ],
                "customFields": {
                    "offerEnabled": true,
                    "offerPlacement": "top",
                    "imageUrl": "https://example.com/promo-1.png",
                    "inAppOperation": "Mobile.SomeOperation",
                    "modalVariant": "text",
                    "buttonText": "Accept",
                    "actionUrl": "https://example.com",
                    "formId": "1"
                }
            },
            {
                "ids": { "externalId": "promo-87654321" },
                "description": "Second promo description",
                "endDateTime": "2026-12-31T21:00:00Z",
                "endDateTimeUtc": "2026-12-31T21:00:00Z",
                "name": "Second promo",
                "startDateTime": "2026-01-02T03:04:06.94785Z",
                "startDateTimeUtc": "2026-01-02T03:04:06.94785Z",
                "timeZoneMode": "project",
                "customFields": {
                    "offerEnabled": true,
                    "offerPlacement": "top",
                    "imageUrl": "https://example.com/promo-2.webp",
                    "inAppOperation": "Mobile.SomeOperation",
                    "modalVariant": "image",
                    "modalImageUrl": "https://example.com/modal-2.jpg",
                    "buttonText": "Get two",
                    "actionUrl": "https://example.com",
                    "formId": "2"
                }
            }
        ]
    }
    """.utf8)

    @Test("A production-shaped payload with 5- and 6-digit fractional seconds and a limit of an unknown kind decodes and survives re-encoding")
    func decodesProductionShapedPayload() throws {
        let response = try JSONDecoder().decode(OperationResponse.self, from: Self.productionShapedJSON)

        let actions = try #require(response.promoAction)
        try #require(actions.count == 2)
        #expect(actions[0].name == "First promo")
        #expect(actions[0].ids?["externalId"] == "promo-12345678")

        let reference = try #require(ISO8601DateFormatter().date(from: "2026-01-02T03:04:05Z"))
        let start = try #require(actions[0].startDateTimeUtc).date
        #expect(abs(start.timeIntervalSince(reference)) < 1.0)

        let limit = try #require(actions[0].limits?.first)
        #expect(limit.untilDateTimeUtc?.date == ISO8601DateFormatter().date(from: "2026-11-30T21:00:00Z"))
        #expect(limit.amount?.type == .unknown)
        #expect(limit.amount?.value == 3)

        let dict = try reEncodedDictionary(of: response)
        let encodedActions = try #require(dict["promoActions"] as? [[String: Any]])
        try #require(encodedActions.count == 2)
        let customFields = try #require(encodedActions[0]["customFields"] as? [String: Any])
        #expect(customFields["offerEnabled"] as? Bool == true)
        #expect(customFields["offerPlacement"] as? String == "top")
        #expect(customFields["formId"] as? String == "1")
    }

    @Test("A response without promo actions decodes with a nil field and no error")
    func decodesWithoutPromoActions() throws {
        let response = try JSONDecoder().decode(OperationResponse.self,
                                                from: Data(#"{"status": "Success"}"#.utf8))
        #expect(response.promoAction == nil)
        #expect(response.status == .success)
    }

    @Test("An error reaches a Flutter or React Native app as a JSON with its kind and what the server said", arguments: [
        (
            .validationError(ValidationError(status: .validationError, validationMessages: [ValidationMessage(message: "Too short", location: "/customer/mobilePhone")])),
            #"{"type":"MindboxError","data":{"status":"ValidationError","validationMessages":[{"message":"Too short","location":"/customer/mobilePhone"}]}}"#
        ),
        (
            .protocolError(ProtocolError(status: .protocolError, errorMessage: "Unknown operation", httpStatusCode: 400, errorId: "id-9")),
            #"{"type":"MindboxError","data":{"status":"ProtocolError","errorMessage":"Unknown operation","errorId":"id-9","httpStatusCode":"400"}}"#
        ),
        (
            .serverError(ProtocolError(status: .internalServerError, errorMessage: "Try later", httpStatusCode: 503)),
            #"{"type":"MindboxError","data":{"status":"InternalServerError","errorMessage":"Try later","errorId":"","httpStatusCode":"503"}}"#
        ),
        (
            .connectionError,
            #"{"type":"NetworkError","data":{"httpStatusCode":"null","errorMessage":"Connection error"}}"#
        )
    ] as [(MindboxError, String)])
    func errorReachesAWrapperAsJSON(error: MindboxError, expected: String) throws {
        #expect(try Self.object(error.createJSON()) == Self.object(expected))
    }

    @Test("An error of the SDK itself reaches a Flutter or React Native app with its key and reason")
    func ownErrorReachesAWrapper() throws {
        let error = MindboxError.internalError(InternalError(errorKey: .invalidConfiguration, reason: "Not initialized"))

        let json = try Self.object(error.createJSON())

        #expect(json["type"] as? String == "InternalError")
        let data = try #require(json["data"] as? [String: Any])
        #expect(data["errorKey"] as? String == "Invalid_Configuration")
        #expect(data["errorName"] as? String == "Not initialized")
    }

    private static func object(_ json: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
    }
}

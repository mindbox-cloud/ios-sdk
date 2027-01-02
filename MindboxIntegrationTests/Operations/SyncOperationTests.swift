//
//  SyncOperationTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Operations {
    @MainActor
    @Suite("Operations with an answer")
    struct SyncOperationTests {
        private let app: App
        private let installation: ServerRequest

        init() async throws {
            app = try await App()
            try app.launch()
            installation = try await app.server.operation("MobilePush.ApplicationInstalled")
        }

        @Test("An operation reaches the server under its name, from this phone, with the body the app wrote, and asks for a JSON")
        func operationReachesTheServer() async throws {
            let json = #"{"customer": {"ids": {"mindboxId": "2305"}}, "pointOfContact": "Скидка \"50%\"", "price": 99.5}"#

            let segment = try await answer { Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Segment", json: json, completion: $0) }

            #expect(JSONText.of(try segment.result.get().createJSON()) == JSONText.of(#"{"status": "Success"}"#))
            _ = try await answer { Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Next", json: "{}", completion: $0) }
            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled", "Integration.Segment", "Integration.Next"])
            let operation = try await app.server.operation("Integration.Segment")
            #expect(operation.method == "POST")
            #expect(operation.url.host == "api.example.com")
            #expect(operation.url.path == "/v3/operations/sync")
            #expect(operation.parameterNames == ["endpointId", "operation", "deviceUUID"])
            #expect(operation.deviceUUID == installation.deviceUUID)
            #expect(operation.headers["Accept"] == "application/json")
            #expect(operation.bodyText == JSONText.of(json))
        }

        @Test("The app receives every section of the answer")
        func appReceivesTheAnswer() async throws {
            let json = """
            {
              "status": "Success",
              "customer": {"ids": {"mindboxId": "2305"}, "firstName": "Anna", "sex": "female", "mobilePhone": 79990000000, "processingStatus": "Found"},
              "productList": [{"product": {"ids": {"website": "sneakers-42"}, "name": "Sneakers"}, "count": 2, "price": 99.5}],
              "setProductCountInList": {"product": {"ids": {"website": "sneakers-42"}}, "count": 2},
              "recommendations": [{"ids": {"website": "socks-1"}, "name": "Socks", "price": 5, "url": "https://example.com/socks"}],
              "customerSegmentations": [{"segmentation": {"ids": {"externalId": "loyalty"}}, "segment": {"ids": {"externalId": "gold"}}}],
              "promoCode": {"ids": {"code": "SPRING"}, "isUsed": false, "issueStatus": "Issued"},
              "personalOffers": [{"product": {"ids": {"website": "sneakers-42"}}}],
              "balances": [{"total": 100, "available": 90, "blocked": 10, "systemName": "bonus"}],
              "discountCards": [{"ids": {"number": "1234"}}],
              "promoActions": [
                {
                  "ids": {"externalId": "spring-sale"},
                  "name": "Spring sale",
                  "description": "10% off everything",
                  "customFields": {"place": "top", "isNew": true},
                  "limits": [{"type": "personalLimit", "amount": {"type": "quantity", "value": 3}, "used": {"amount": 1}}]
                },
                {"name": "Second action"}
              ],
              "retailOrderStatistics": {"totalPaidAmount": 1990.5}
            }
            """
            app.server.answer("Integration.Everything", with: json)

            let answer = try await answer {
                let body = OperationBodyRequest()
                body.pointOfContact = "main-screen"
                Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Everything", operationBody: body, completion: $0)
            }

            #expect(answer.isOnMainThread)
            let received = JSONText.of(try answer.result.get().createJSON())
            #expect(received == JSONText.of(json))
            #expect(try await app.server.operation("Integration.Everything").bodyText == JSONText.of(#"{"pointOfContact": "main-screen"}"#))
        }

        @Test("When the server refuses an operation, the app learns which field is wrong")
        func refusalNamesTheField() async throws {
            app.server.answer("Integration.Register", with: """
            {
              "status": "ValidationError",
              "validationMessages": [{"message": "The phone is too short", "location": "/customer/mobilePhone"}]
            }
            """)

            let answer = try await answer {
                Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Register", json: #"{"customer": {"mobilePhone": "1"}}"#, completion: $0)
            }

            #expect(answer.isOnMainThread)
            #expect(wrongFields(answer) == ["/customer/mobilePhone: The phone is too short"])
        }

        enum WrongCall: CaseIterable {
            case nameWithJSON
            case nameWithBody
            case nameWithOwnResponseType
            case json
        }

        @Test("A call the SDK cannot send is answered with an error that names what is wrong", arguments: WrongCall.allCases)
        func wrongCallIsAnswered(_ call: WrongCall) async throws {
            let name = "Мой заказ"
            switch call {
            case .nameWithJSON:
                try await expectRefusal(of: "operationSystemName") {
                    Mindbox.shared.executeSyncOperation(operationSystemName: name, json: "{}", completion: $0)
                }
            case .nameWithBody:
                try await expectRefusal(of: "operationSystemName") {
                    Mindbox.shared.executeSyncOperation(operationSystemName: name, operationBody: OperationBodyRequest(), completion: $0)
                }
            case .nameWithOwnResponseType:
                try await expectRefusal(of: "operationSystemName") {
                    Mindbox.shared.executeSyncOperation(
                        operationSystemName: name,
                        operationBody: OperationBodyRequest(),
                        customResponseType: Bonuses.self,
                        completion: $0
                    )
                }
            case .json:
                try await expectRefusal(of: "operationBody") {
                    Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Broken", json: #"{"customer": "#, completion: $0)
                }
            }
        }

        @Test("An app that names its own type of the answer receives its own fields")
        func ownResponseTypeIsFilled() async throws {
            app.server.answer("Integration.Bonuses", with: #"{"status": "Success", "bonuses": {"gold": 12}}"#)

            let answer = try await answer {
                let body = OperationBodyRequest()
                body.pointOfContact = "main-screen"
                Mindbox.shared.executeSyncOperation(
                    operationSystemName: "Integration.Bonuses",
                    operationBody: body,
                    customResponseType: Bonuses.self,
                    completion: $0
                )
            }

            #expect(answer.isOnMainThread)
            #expect(try answer.result.get().bonuses == ["gold": 12])
            #expect(try await app.server.operation("Integration.Bonuses").bodyText == JSONText.of(#"{"pointOfContact": "main-screen"}"#))
        }

        private struct Bonuses: OperationResponseType {
            let status: Status
            let bonuses: [String: Int]
        }

        private func expectRefusal<Response>(
            of argument: String,
            call: @escaping @Sendable (@escaping @Sendable (Result<Response, MindboxError>) -> Void) -> Void
        ) async throws {
            let answer = try await answer(to: call)
            #expect(answer.isOnMainThread)
            #expect(wrongFields(answer).count == 1)
            #expect(wrongFields(answer).allSatisfy { $0.hasPrefix("\(argument): ") })
        }

        private func wrongFields<Response>(_ answer: Answer<Response>) -> [String] {
            guard case let .failure(.validationError(error)) = answer.result else { return ["\(answer.result)"] }
            return error.validationMessages.map { "\($0.location ?? "nowhere"): \($0.message ?? "no message")" }
        }
    }
}

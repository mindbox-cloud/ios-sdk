//
//  MBNetworkFetcherResponseHandlingTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("What an answer of the server means", .serialized, .tags(.customOperation))
struct MBNetworkFetcherResponseHandlingTests {

    private static let validationError = """
    {"status":"ValidationError","validationMessages":[{"message":"Invalid email","location":"/customer/email"}]}
    """

    @Test("An answer of the server is a success or an error of its own kind, with the code and the words of the server", arguments: [
        (200, #"{"status":"Success"}"#, "success"),
        (200, #"{"status":"TransactionAlreadyProcessed"}"#, "success"),
        (200, "not json", "success"),
        (200, nil, "success"),
        (200, validationError, "validation error: /customer/email Invalid email"),
        (200, #"{"status":"ProtocolError"}"#, "invalid response"),
        (200, #"{"status":"InternalServerError"}"#, "invalid response"),
        (200, #"{"status":"SomethingUnexpected"}"#, "invalid response"),
        (299, #"{"status":"Success"}"#, "success"),
        (300, "", "invalid response"),
        (399, "", "invalid response"),
        (400, validationError, "validation error: /customer/email Invalid email"),
        (400, #"{"status":"ProtocolError","errorMessage":"Bad request","httpStatusCode":400}"#, "protocol error 400: Bad request"),
        (400, #"{"status":"Success"}"#, "protocol error 400: Client error"),
        (400, "not json", "protocol error 400: Client error"),
        (403, "Forbidden", "protocol error 403: Client error"),
        (404, "not json", "protocol error 404: Invalid request url"),
        (429, #"{"status":"ProtocolError","errorMessage":"Rate limit exceeded","httpStatusCode":429}"#, "protocol error 429: Rate limit exceeded"),
        (500, #"{"status":"InternalServerError","errorMessage":"Temporary unavailability","httpStatusCode":500}"#, "server error 500: Temporary unavailability"),
        (503, #"{"status":"InternalServerError","errorMessage":"Service Unavailable","httpStatusCode":503}"#, "server error 503: Service Unavailable"),
        (502, "Bad Gateway", "server error 502"),
        (499, "", "protocol error 499: Client error"),
        (500, nil, "server error 500"),
        (599, "", "server error 599")
    ] as [(Int, String?, String)])
    func answerIsASuccessOrAnErrorOfItsOwnKind(code: Int, body: String?, expected: String) async throws {
        let fetcher = try Self.fetcher(answering: code, body)

        let answer = await withCheckedContinuation { continuation in
            fetcher.request(route: FetchInAppGeoRoute()) { continuation.resume(returning: $0) }
        }

        #expect(Self.describe(answer.map { "success" }) == expected)
    }

    @Test("An answer the app waits for as its own type is read, and one that does not fit the type is an error", arguments: [
        (200, #"{"status":"Success","city_id":10,"region_id":20,"country_id":30}"#, true, "10 20 30"),
        (200, #"{"city_id":10,"region_id":20,"country_id":30}"#, false, "10 20 30"),
        (200, #"{"status":"Success"}"#, true, "internal error Error_parsing"),
        (200, nil, true, "internal error Error_parsing"),
        (403, "Forbidden", false, "protocol error 403: Client error")
    ] as [(Int, String?, Bool, String)])
    func answerIsReadAsTheTypeOfTheApp(code: Int, body: String?, needBaseResponse: Bool, expected: String) async throws {
        let fetcher = try Self.fetcher(answering: code, body)

        let answer = await withCheckedContinuation { continuation in
            fetcher.request(type: InAppGeoResponse.self, route: FetchInAppGeoRoute(), needBaseResponse: needBaseResponse) {
                continuation.resume(returning: $0)
            }
        }

        #expect(Self.describe(answer.map { "\($0.city) \($0.region) \($0.country)" }) == expected)
    }

    @Test("A page gets the answer of the server byte for byte, whatever is in it, and an error when the server refused", arguments: [
        (200, validationError, validationError),
        (200, #"{"status":"Success"}"#, #"{"status":"Success"}"#),
        (200, #"{"customer":{"email":"a@b.c"},"link":"https:\/\/b.c"}"#, #"{"customer":{"email":"a@b.c"},"link":"https:\/\/b.c"}"#),
        (200, "hello world", "hello world"),
        (403, "Forbidden", "protocol error 403: Client error"),
        (500, #"{"status":"InternalServerError","errorMessage":"Boom","httpStatusCode":500}"#, "server error 500: Boom")
    ])
    func rawAnswerComesByteForByte(code: Int, body: String, expected: String) async throws {
        let fetcher = try Self.fetcher(answering: code, body)

        let answer = await withCheckedContinuation { continuation in
            fetcher.requestRaw(route: FetchInAppGeoRoute()) { continuation.resume(returning: $0) }
        }

        #expect(Self.describe(answer.map { String(decoding: $0, as: UTF8.self) }) == expected)
    }

    @Test("Without a connection the app is told that it was the connection")
    func noConnectionIsSaidToBeTheConnection() async throws {
        let fetcher = try Self.fetcher { _ in throw URLError(.notConnectedToInternet) }

        let answer = await withCheckedContinuation { continuation in
            fetcher.request(route: FetchInAppGeoRoute()) { continuation.resume(returning: $0) }
        }

        #expect(Self.describe(answer.map { "success" }) == "connection error")
    }

    @Test("A page that asks before the SDK has its settings gets an error that says so")
    func rawRequestWithoutSettingsIsRefused() async {
        let fetcher = MBNetworkFetcher(persistenceStorage: MockPersistenceStorage(), session: .shared)

        let answer = await withCheckedContinuation { continuation in
            fetcher.requestRaw(route: FetchInAppGeoRoute()) { continuation.resume(returning: $0) }
        }

        #expect(Self.describe(answer.map { _ in "success" }) == "internal error Invalid_Configuration")
    }

    private static func fetcher(answering code: Int, _ body: String?) throws -> MBNetworkFetcher {
        try fetcher { request in
            let response = try #require(request.url.flatMap { HTTPURLResponse(url: $0, statusCode: code, httpVersion: nil, headerFields: nil) })
            return (response, body.map { Data($0.utf8) })
        }
    }

    private static func fetcher(answering answer: @escaping (URLRequest) throws -> (HTTPURLResponse, Data?)) throws -> MBNetworkFetcher {
        StubURLProtocol.answer = answer
        let persistenceStorage = MockPersistenceStorage()
        persistenceStorage.configuration = try MBConfiguration(endpoint: "test-endpoint", domain: "api.mindbox.ru")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return MBNetworkFetcher(persistenceStorage: persistenceStorage, session: URLSession(configuration: configuration))
    }

    private static func describe(_ answer: Result<String, MindboxError>) -> String {
        switch answer {
        case let .success(text):
            return text
        case let .failure(.validationError(error)):
            return "validation error: " + error.validationMessages.map { "\($0.location ?? "") \($0.message ?? "")" }.joined(separator: ", ")
        case let .failure(.protocolError(error)):
            return "protocol error \(error.httpStatusCode): \(error.errorMessage)"
        case let .failure(.serverError(error)):
            let madeByTheSDK = error.errorMessage.hasPrefix("MindboxError.serverError.")
            return "server error \(error.httpStatusCode)" + (madeByTheSDK ? "" : ": \(error.errorMessage)")
        case let .failure(.internalError(error)):
            return "internal error \(error.errorKey)"
        case .failure(.invalidResponse):
            return "invalid response"
        case .failure(.connectionError):
            return "connection error"
        case let .failure(.unknown(error)):
            return "unknown error \(error)"
        }
    }
}

private final class StubURLProtocol: URLProtocol {

    static var answer: ((URLRequest) throws -> (HTTPURLResponse, Data?))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let answer = Self.answer else { throw URLError(.badServerResponse) }
            let (response, data) = try answer(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let data {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

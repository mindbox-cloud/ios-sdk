//
//  ByOperationDynamicParamsLoaderTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 23.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
import class MindboxLogger.Locked
@_spi(Internal) @testable import Mindbox

@Suite("By-operation dynamic params loader")
struct ByOperationDynamicParamsLoaderTests {

    private let ticketService = TicketServiceSpy()

    private func makeLoader(_ strategy: DynamicParamsLoadingStrategy.ByOperation = ByOperationStub.strategy(),
                            repository: OperationRepositoryStub,
                            operationTimeout: TimeInterval = 3) -> ByOperationDynamicParamsLoader {
        ByOperationDynamicParamsLoader(strategy: strategy,
                                       ticketService: ticketService,
                                       eventRepository: repository,
                                       operationTimeout: operationTimeout)
    }

    private func load(_ strategy: DynamicParamsLoadingStrategy.ByOperation = ByOperationStub.strategy(required: false),
                      answer json: String) async -> DynamicParamsLoadResult {
        let loader = makeLoader(strategy, repository: OperationRepositoryStub(json: json))
        return await withCheckedContinuation { continuation in
            loader.load { [loader] in
                _ = loader
                continuation.resume(returning: $0)
            }
        }
    }

    private func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private final class Results {
        @Locked private var results: [DynamicParamsLoadResult] = []
        var all: [DynamicParamsLoadResult] { results }
        func append(_ result: DynamicParamsLoadResult) { $results.mutate { $0.append(result) } }
    }

    @Test("A required ticket is asked with the timeout of the config and the operation waits for it")
    func operationWaitsForTicket() async {
        let repository = OperationRepositoryStub(json: ByOperationStub.rendered)
        let results = Results()
        let loader = makeLoader(ByOperationStub.strategy(timeout: 1.5), repository: repository)

        loader.load(completion: results.append)
        await pause(0.05)

        #expect(ticketService.timeouts == [1.5])
        #expect(repository.events.isEmpty)
        #expect(results.all.isEmpty)

        ticketService.answerAll(with: .ticket("secret"))
        _ = await pollUntil(deadline: 2, value: { results.all.count }, condition: { $0 == 1 })

        #expect(repository.operations == ["Template.Personalize"])
        #expect(results.all == [.success(["html": .string("<p>personal</p>")])])
    }

    @Test("The ticket joins the customer of the body and keeps everything else in it")
    func ticketJoinsCustomer() async {
        let repository = OperationRepositoryStub(json: ByOperationStub.rendered)
        let strategy = ByOperationStub.strategy(body: ["revisionId": .string("r"),
                                                       "customer": .object(["ids": .object(["websiteId": .int(1)])])])
        let loader = makeLoader(strategy, repository: repository)

        loader.load { _ in }
        ticketService.answerAll(with: .ticket("secret"))
        _ = await pollUntil(deadline: 2, value: { repository.events.count }, condition: { $0 == 1 })

        #expect(repository.payloads == [.object(["revisionId": .string("r"),
                                                 "customer": .object(["ids": .object(["websiteId": .int(1)]),
                                                                      "authenticationTicket": .string("secret")])])])
        #expect(repository.events.first?.type == .syncEvent)
        #expect(repository.events.first?.isConfidential == true)
    }

    @Test("Without a customer in the body the ticket creates one")
    func ticketCreatesCustomer() async {
        let repository = OperationRepositoryStub(json: ByOperationStub.rendered)
        let loader = makeLoader(ByOperationStub.strategy(body: ["type": .string("inapps")]), repository: repository)

        loader.load { _ in }
        ticketService.answerAll(with: .ticket("secret"))
        _ = await pollUntil(deadline: 2, value: { repository.events.count }, condition: { $0 == 1 })

        #expect(repository.payloads == [.object(["type": .string("inapps"),
                                                 "customer": .object(["authenticationTicket": .string("secret")])])])
    }

    @Test("Without a ticket the operation goes with the body of the config",
          arguments: [TicketOutcome.noProvider, .noTicket, .timedOut, .providerFailed(errorCode: "test 1")])
    func noTicketSendsBodyAsIs(outcome: TicketOutcome) async {
        let repository = OperationRepositoryStub(json: ByOperationStub.rendered)
        let loader = makeLoader(repository: repository)

        loader.load { _ in }
        ticketService.answerAll(with: outcome)
        _ = await pollUntil(deadline: 2, value: { repository.events.count }, condition: { $0 == 1 })

        #expect(repository.payloads == [.object(["revisionId": .string("revision-id"), "type": .string("inapps")])])
    }

    @Test("The answer carries the warnings of its ticket request", arguments: [
        (TicketOutcome.providerFailed(errorCode: "NSURLErrorDomain -1004"),
         [InappShowWarning(reason: .ticketProviderFailed, details: "NSURLErrorDomain -1004")]),
        (.timedOut, [InappShowWarning(reason: .ticketProviderTimeout, details: nil)]),
        (.ticket("secret"), []),
        (.noTicket, []),
        (.noProvider, [])
    ])
    func answerCarriesTicketWarnings(outcome: TicketOutcome, warnings: [InappShowWarning]) async {
        let results = Results()
        let loader = makeLoader(repository: OperationRepositoryStub(json: ByOperationStub.rendered))

        loader.load(completion: results.append)
        ticketService.answerAll(with: outcome)
        _ = await pollUntil(deadline: 2, value: { results.all.count }, condition: { $0 == 1 })

        #expect(results.all == [.success(["html": .string("<p>personal</p>")], warnings: warnings)])
    }

    @Test("The loader reports how long its ticket request waited for the app to return")
    func loaderReportsAppReturnWait() async {
        let results = Results()
        let loader = makeLoader(ByOperationStub.strategy(), repository: OperationRepositoryStub(json: ByOperationStub.rendered))

        loader.load(completion: results.append)
        await pause(0.05)
        #expect(loader.appReturnWait == 0)

        ticketService.answerAll(with: .ticket("secret"), appReturnWait: 15)
        _ = await pollUntil(deadline: 2, value: { results.all.count }, condition: { $0 == 1 })

        #expect(loader.appReturnWait == 15)
    }

    @Test("A ticket that is not required is not asked for")
    func optionalTicketIsNotAsked() async {
        let repository = OperationRepositoryStub(json: ByOperationStub.rendered)
        let loader = makeLoader(ByOperationStub.strategy(required: false), repository: repository)

        loader.load { _ in }
        _ = await pollUntil(deadline: 2, value: { repository.events.count }, condition: { $0 == 1 })

        #expect(ticketService.timeouts.isEmpty)
        #expect(repository.payloads == [.object(["revisionId": .string("revision-id"), "type": .string("inapps")])])
    }

    @Test("Values are taken by their paths with their types")
    func valuesByPaths() async {
        let result = await load(ByOperationStub.strategy(required: false,
                                                         successCondition: [:],
                                                         params: ["a": "x.y", "b": "n", "c": "list"]),
                                answer: #"{"status":"Success","x":{"y":true},"n":2.5,"list":[1]}"#)

        #expect(result == .success(["a": .bool(true), "b": .double(2.5), "c": .array([.int(1)])]))
    }

    @Test("The success condition compares numbers by value and null with a missing field")
    func successConditionHolds() async {
        let result = await load(ByOperationStub.strategy(required: false,
                                                         successCondition: ["count": .double(2), "error": .null, "gone.deep": .null],
                                                         params: ["a": "count"]),
                                answer: #"{"status":"Success","count":2,"error":null}"#)

        #expect(result == .success(["a": .int(2)]))
    }

    @Test("An answer that does not fit the strategy fails as content", arguments: [
        ("[]", "Operation Template.Personalize answered with something other than a JSON object"),
        ("oops", "Operation Template.Personalize answered with something other than a JSON object"),
        (#"{"status":"ValidationError"}"#, "Operation Template.Personalize answered with status ValidationError"),
        (#"{"personalizerResult":{"status":"Rendered","html":"x"}}"#, "Operation Template.Personalize answered with status null"),
        (#"{"status":"\#(String(repeating: "s", count: 70))"}"#,
         "Operation Template.Personalize answered with status \(String(repeating: "s", count: 64))"),
        (#"{"status":"Success","personalizerResult":{"status":"Skipped","html":"x"}}"#,
         #"Operation Template.Personalize answer does not meet the success condition: personalizerResult.status is not "Rendered""#),
        (#"{"status":"Success"}"#,
         #"Operation Template.Personalize answer does not meet the success condition: personalizerResult.status is not "Rendered""#)
    ])
    func unfitAnswerFails(json: String, details: String) async {
        #expect(await load(answer: json) == .failure(DynamicParamsLoadFailure(kind: .content, details: details)))
    }

    @Test("A missing or empty value fails the load", arguments: ["", #","html":null"#, #","html":"  ""#, #","html":[]"#, #","html":{}"#])
    func emptyValueFails(field: String) async {
        let result = await load(answer: #"{"status":"Success","personalizerResult":{"status":"Rendered"\#(field)}}"#)

        #expect(result == .failure(DynamicParamsLoadFailure(
            kind: .content,
            details: "Operation Template.Personalize answer has no value at personalizerResult.html for param html"
        )))
    }

    @Test("A failed request fails the load without the body of the answer")
    func failedRequest() async {
        let serverError = ProtocolError(status: .internalServerError, errorMessage: "secret body", httpStatusCode: 500)
        let clientError = ProtocolError(status: .protocolError, errorMessage: "secret body", httpStatusCode: 403)
        let cases: [(MindboxError, DynamicParamsLoadFailure)] = [
            (.serverError(serverError), .init(kind: .network, details: "Operation Template.Personalize failed: ServerError, statusCode=500")),
            (.protocolError(clientError), .init(kind: .network, details: "Operation Template.Personalize failed: ProtocolError, statusCode=403")),
            (.connectionError, .init(kind: .network, details: "Operation Template.Personalize failed: ConnectionError")),
            (.internalError(InternalError(errorKey: .invalidConfiguration, reason: "secret")), .init(kind: .content, details: "Operation Template.Personalize failed: InternalError"))
        ]

        for (error, failure) in cases {
            let loader = makeLoader(ByOperationStub.strategy(required: false), repository: OperationRepositoryStub(answer: .failure(error)))
            let result = await withCheckedContinuation { continuation in
                loader.load { continuation.resume(returning: $0) }
            }
            #expect(result == .failure(failure))
        }
    }

    @Test("An operation without an answer fails by its own timeout, and the late answer is ignored")
    func operationTimesOut() async {
        let repository = OperationRepositoryStub()
        let results = Results()
        let loader = makeLoader(ByOperationStub.strategy(required: false), repository: repository, operationTimeout: 0.1)

        loader.load(completion: results.append)
        _ = await pollUntil(deadline: 2, value: { results.all.count }, condition: { $0 == 1 })
        repository.answerHeld(with: .success(Data(ByOperationStub.rendered.utf8)))
        await pause(0.05)

        #expect(results.all == [.failure(DynamicParamsLoadFailure(
            kind: .network,
            details: "Operation Template.Personalize did not answer within 100 ms"
        ))])
        #expect(repository.events.count == 1)
    }

    @Test("The time spent on the ticket does not count towards the timeout of the operation")
    func ticketTimeIsNotOperationTime() async {
        let results = Results()
        let loader = makeLoader(repository: OperationRepositoryStub(json: ByOperationStub.rendered), operationTimeout: 0.2)

        loader.load(completion: results.append)
        await pause(0.3)
        #expect(results.all.isEmpty)

        ticketService.answerAll(with: .ticket("secret"))
        _ = await pollUntil(deadline: 2, value: { results.all.count }, condition: { $0 == 1 })

        #expect(results.all == [.success(["html": .string("<p>personal</p>")])])
    }

    @Test("Cancel while waiting for the ticket cancels its request and sends no operation")
    func cancelDuringTicket() async {
        let repository = OperationRepositoryStub(json: ByOperationStub.rendered)
        let results = Results()
        let loader = makeLoader(repository: repository)

        loader.load(completion: results.append)
        loader.cancel()
        ticketService.answerAll(with: .ticket("secret"))
        await pause(0.05)

        #expect(ticketService.cancelledCount == 1)
        #expect(repository.events.isEmpty)
        #expect(results.all.isEmpty)
    }

    @Test("Cancel while waiting for the operation silences its answer")
    func cancelDuringOperation() async {
        let repository = OperationRepositoryStub()
        let results = Results()
        let loader = makeLoader(ByOperationStub.strategy(required: false), repository: repository, operationTimeout: 0.1)

        loader.load(completion: results.append)
        loader.cancel()
        repository.answerHeld(with: .success(Data(ByOperationStub.rendered.utf8)))
        await pause(0.2)

        #expect(repository.events.count == 1)
        #expect(results.all.isEmpty)
    }
}

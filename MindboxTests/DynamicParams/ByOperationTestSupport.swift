//
//  ByOperationTestSupport.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 23.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import class MindboxLogger.Locked
@_spi(Internal) @testable import Mindbox

enum ByOperationStub {

    static let rendered = #"{"status":"Success","personalizerResult":{"status":"Rendered","html":"<p>personal</p>"}}"#

    static func json(operation: String = "Template.Personalize", required: Bool = true, timeout: String = "00:00:02") -> String {
        """
        { "$type": "ByOperationLoadingStrategy", "operation": "\(operation)",
          "ticket": { "required": \(required), "timeout": "\(timeout)" },
          "body": { "revisionId": "revision-id", "type": "inapps" },
          "successCondition": { "personalizerResult.status": "Rendered" },
          "params": { "html": "personalizerResult.html" } }
        """
    }

    static func strategy(operation: String = "Template.Personalize",
                         required: Bool = true,
                         timeout: TimeInterval = 2,
                         body: [String: JSONValue] = ["revisionId": .string("revision-id"), "type": .string("inapps")],
                         successCondition: [String: JSONValue] = ["personalizerResult.status": .string("Rendered")],
                         params: [String: String] = ["html": "personalizerResult.html"]) -> DynamicParamsLoadingStrategy.ByOperation {
        .init(ticket: .init(required: required, timeout: timeout),
              operation: operation,
              body: body,
              successCondition: successCondition,
              params: params)
    }
}

final class OperationRepositoryStub: EventRepository {

    @Locked private var sent: [Event] = []
    @Locked private var held: [(Result<Data, MindboxError>) -> Void] = []
    @Locked var answer: Result<Data, MindboxError>?

    init(answer: Result<Data, MindboxError>? = nil) {
        self.answer = answer
    }

    convenience init(json: String) {
        self.init(answer: .success(Data(json.utf8)))
    }

    var events: [Event] { sent }

    var operations: [String] { sent.compactMap { BodyDecoder<CustomEvent>(decodable: $0.body)?.body.name } }

    var payloads: [JSONValue?] {
        sent.map { event in
            guard let payload = BodyDecoder<CustomEvent>(decodable: event.body)?.body.payload else { return nil }
            return try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8))
        }
    }

    func answerHeld(with result: Result<Data, MindboxError>) {
        $held.exchange([]).forEach { $0(result) }
    }

    func sendRaw(event: Event, completion: @escaping (Result<Data, MindboxError>) -> Void) {
        $sent.mutate { $0.append(event) }
        guard let answer else {
            $held.mutate { $0.append(completion) }
            return
        }
        DispatchQueue.main.async { completion(answer) }
    }

    func send(event: Event, completion: @escaping (Result<Void, MindboxError>) -> Void) {}

    func send<T>(type: T.Type, event: Event, completion: @escaping (Result<T, MindboxError>) -> Void) where T: Decodable {}

    func cancelAllRequests() {}
}

final class HeldDynamicParamsLoader: DynamicParamsLoader {

    @Locked private var completion: ((DynamicParamsLoadResult) -> Void)?
    @Locked private var cancels = 0
    private let result: DynamicParamsLoadResult?
    let appReturnWait: TimeInterval

    init(result: DynamicParamsLoadResult? = nil, appReturnWait: TimeInterval = 0) {
        self.result = result
        self.appReturnWait = appReturnWait
    }

    var isWaiting: Bool { completion != nil }

    var cancelCount: Int { cancels }

    func load(completion: @escaping (DynamicParamsLoadResult) -> Void) {
        guard let result else {
            self.completion = completion
            return
        }
        completion(result)
    }

    func cancel() {
        $cancels.mutate { $0 += 1 }
    }

    func answer(_ result: DynamicParamsLoadResult) {
        $completion.exchange(nil)?(result)
    }
}

final class OperationLoaders {

    @Locked private var requested: [String] = []
    private let loaders: [String: HeldDynamicParamsLoader]

    init(_ loaders: [String: HeldDynamicParamsLoader] = [:]) {
        self.loaders = loaders
    }

    var operations: [String] { requested }

    func make(_ strategy: DynamicParamsLoadingStrategy.ByOperation) -> DynamicParamsLoader {
        $requested.mutate { $0.append(strategy.operation) }
        return loaders[strategy.operation] ?? HeldDynamicParamsLoader(result: .failure(.init(kind: .content, details: "unexpected operation")))
    }
}

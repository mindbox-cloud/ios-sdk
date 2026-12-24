//
//  DynamicParamsFormBuilderTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 18.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
import class MindboxLogger.Locked
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params in the form builder")
struct DynamicParamsFormBuilderTests {

    private static let fileUrl = URL(string: "https://params.test/file.json")!

    private let facade: MockInAppConfigurationDataFacade

    init() {
        TestConfiguration.configure()
        guard let mock = DI.injectOrFail(InAppConfigurationDataFacadeProtocol.self) as? MockInAppConfigurationDataFacade else {
            fatalError("Expected MockInAppConfigurationDataFacade from DI")
        }
        facade = mock
    }

    private static func byUrl(params: [String: String] = ["html": "html"]) -> DynamicParamsLoadingStrategy {
        .byUrl(.init(url: fileUrl, params: params))
    }

    private static func transition(id: String,
                                   strategy: DynamicParamsLoadingStrategy?,
                                   tags: [String: String]? = nil) -> InAppTransitionData {
        let layer = WebviewContentBackgroundLayer(baseUrl: "https://inapp.local/popup",
                                                  contentUrl: "https://mindbox.ru/c.html",
                                                  params: [:],
                                                  dynamicParamsLoadingStrategy: strategy)
        let content = ModalFormVariant(content: InappFormVariantContent(background: ContentBackground(layers: [.webview(layer)]),
                                                                        elements: nil))
        return InAppTransitionData(inAppId: id, isPriority: false, delayTime: nil, content: .modal(content), frequency: nil, tags: tags)
    }

    private func builder(report: ImageFailureReport,
                         timeout: TimeInterval = 3,
                         loader: @escaping (DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoader) -> InappFormBuilder {
        InappFormBuilder(dataFacade: facade,
                         imageFailures: report,
                         dynamicParamsPreloader: DynamicParamsPreloader(timeout: timeout, makeLoader: loader))
    }

    private func failures(of id: String) -> [DynamicParamsFailureRecord] {
        facade.dynamicParamsFailures.filter { $0.inappId == id }
    }

    @Test("Loaded values become extra params and override the caller's ones with the same name")
    func loadedValuesOverrideCallerParams() {
        let id = UUID().uuidString
        let loader = StubDynamicParamsLoader(result: .success(["html": .string("<b>file</b>"), "title": .string("T")]))
        let sut = builder(report: .atOnce) { _ in loader }

        let formData = sut.makeFormData(Self.transition(id: id, strategy: Self.byUrl(params: ["html": "html", "title": "title"])),
                                        extraParams: ["html": .string("caller"), "keep": .string("me")],
                                        operation: nil)

        #expect(formData?.extraParams == ["html": .string("<b>file</b>"), "title": .string("T"), "keep": .string("me")])
        #expect(formData?.imagesDict.isEmpty == true)
        #expect(failures(of: id).isEmpty)
    }

    @Test("Loaded values are the only extra params when the caller has none")
    func loadedValuesWithoutCallerParams() {
        let loader = StubDynamicParamsLoader(result: .success(["html": .string("x")]))
        let sut = builder(report: .bufferedForThePass) { _ in loader }

        let formData = sut.makeFormData(Self.transition(id: UUID().uuidString, strategy: Self.byUrl()), extraParams: nil, operation: nil)

        #expect(formData?.extraParams == ["html": .string("x")])
    }

    @Test("The loader is made for the strategy of the layer")
    func loaderGetsTheStrategy() {
        let requested = Locked<[DynamicParamsLoadingStrategy.ByUrl]>(wrappedValue: [])
        let sut = builder(report: .atOnce) { strategy in
            requested.mutate { $0.append(strategy) }
            return StubDynamicParamsLoader(result: .success(["html": .string("x")]))
        }

        _ = sut.makeFormData(Self.transition(id: UUID().uuidString, strategy: Self.byUrl()), extraParams: nil, operation: nil)

        #expect(requested.wrappedValue == [.init(url: Self.fileUrl, params: ["html": "html"])])
    }

    @Test("A failed load builds nothing and is reported in the mode of the builder",
          arguments: [ImageFailureReport.bufferedForThePass, ImageFailureReport.atOnce])
    func failedLoadIsReported(report: ImageFailureReport) {
        let id = UUID().uuidString
        let details = "Unexpected HTTP status 500, url: \(Self.fileUrl.absoluteString)"
        let loader = StubDynamicParamsLoader(result: .failure(DynamicParamsLoadFailure(kind: .network, details: details)))
        let sut = builder(report: report) { _ in loader }

        let formData = sut.makeFormData(Self.transition(id: id, strategy: Self.byUrl(), tags: ["k": "v"]),
                                        extraParams: ["a": .int(1)],
                                        operation: nil)

        let reported = failures(of: id)
        #expect(formData == nil)
        #expect(reported.count == 1)
        #expect(reported.first?.details == details)
        #expect(reported.first?.tags == ["k": "v"])
        #expect(reported.first?.report == report)
    }

    @Test("No answer within the timeout builds nothing and reports the timeout with the url")
    func timeoutIsReported() {
        let id = UUID().uuidString
        let loader = StubDynamicParamsLoader(result: nil)
        let sut = builder(report: .bufferedForThePass, timeout: 0.2) { _ in loader }

        let startedAt = Date()
        let formData = sut.makeFormData(Self.transition(id: id, strategy: Self.byUrl()), extraParams: nil, operation: nil)

        #expect(formData == nil)
        #expect(Date().timeIntervalSince(startedAt) < 2)
        #expect(failures(of: id).map(\.details) == ["Dynamic params were not loaded within 0.2s, url: \(Self.fileUrl.absoluteString)"])
        #expect(loader.cancelCount == 1)
    }

    @Test("An answer that comes after the timeout does not build the in-app")
    func lateAnswerIsIgnored() {
        let id = UUID().uuidString
        let loader = StubDynamicParamsLoader(result: nil, answersAfter: 0.5, lateResult: .success(["html": .string("x")]))
        let sut = builder(report: .atOnce, timeout: 0.1) { _ in loader }

        let formData = sut.makeFormData(Self.transition(id: id, strategy: Self.byUrl()), extraParams: nil, operation: nil)

        #expect(formData == nil)
        #expect(failures(of: id).count == 1)
    }

    @Test("A file the loader failed on is resolved as dynamic params not loaded")
    func failedLoadIsResolvedAsNotLoaded() {
        let loader = StubDynamicParamsLoader(result: .failure(DynamicParamsLoadFailure(kind: .network, details: "failed")))
        let sut = builder(report: .atOnce) { _ in loader }

        let result = sut.resolveFormData(Self.transition(id: UUID().uuidString, strategy: Self.byUrl()), extraParams: nil, operation: nil)

        #expect(result.failure == .dynamicParamsNotLoaded)
    }

    @Test("A file not loaded in time is resolved as dynamic params not loaded")
    func timeoutIsResolvedAsNotLoaded() {
        let loader = StubDynamicParamsLoader(result: nil)
        let sut = builder(report: .atOnce, timeout: 0.2) { _ in loader }

        let result = sut.resolveFormData(Self.transition(id: UUID().uuidString, strategy: Self.byUrl()), extraParams: nil, operation: nil)

        #expect(result.failure == .dynamicParamsNotLoaded)
    }

    @Test("A loaded file resolves to the form")
    func loadedFileIsResolvedAsForm() throws {
        let id = UUID().uuidString
        let loader = StubDynamicParamsLoader(result: .success(["html": .string("x")]))
        let sut = builder(report: .atOnce) { _ in loader }

        let formData = try sut.resolveFormData(Self.transition(id: id, strategy: Self.byUrl()), extraParams: nil, operation: nil).get()

        #expect(formData.inAppId == id)
        #expect(formData.extraParams == ["html": .string("x")])
    }

    @Test("A web view in-app without a strategy resolves to the form")
    func noStrategyIsResolvedAsForm() throws {
        let id = UUID().uuidString
        let sut = builder(report: .atOnce) { _ in StubDynamicParamsLoader(result: nil) }

        let formData = try sut.resolveFormData(Self.transition(id: id, strategy: nil), extraParams: nil, operation: nil).get()

        #expect(formData.inAppId == id)
    }

    @Test("A web view in-app without a strategy is built as before and nothing is requested")
    func noStrategyMeansNoRequest() {
        let id = UUID().uuidString
        let made = Locked<Int>(wrappedValue: 0)
        let sut = builder(report: .atOnce) { _ in
            made.mutate { $0 += 1 }
            return StubDynamicParamsLoader(result: .failure(DynamicParamsLoadFailure(kind: .network, details: "must not be asked")))
        }

        let formData = sut.makeFormData(Self.transition(id: id, strategy: nil), extraParams: ["a": .int(1)], operation: nil)

        #expect(formData?.extraParams == ["a": .int(1)])
        #expect(made.wrappedValue == 0)
        #expect(failures(of: id).isEmpty)
    }

    @Test("A strategy with a ticket does not request the file")
    func ticketStrategyMeansNoRequest() {
        let made = Locked<Int>(wrappedValue: 0)
        let sut = builder(report: .atOnce) { _ in
            made.mutate { $0 += 1 }
            return StubDynamicParamsLoader(result: nil)
        }
        let ticket = DynamicParamsLoadingStrategy.byOperation(ticket: .init(required: true, timeout: 2))

        _ = sut.makeFormData(Self.transition(id: UUID().uuidString, strategy: ticket), extraParams: nil, operation: nil)

        #expect(made.wrappedValue == 0)
    }
}

final class StubDynamicParamsLoader: DynamicParamsLoader {

    private let result: DynamicParamsLoadResult?
    private let answersAfter: TimeInterval
    private let lateResult: DynamicParamsLoadResult?
    @Locked private var cancels = 0

    var cancelCount: Int { cancels }

    init(result: DynamicParamsLoadResult?, answersAfter: TimeInterval = 0, lateResult: DynamicParamsLoadResult? = nil) {
        self.result = result
        self.answersAfter = answersAfter
        self.lateResult = lateResult
    }

    func load(completion: @escaping (DynamicParamsLoadResult) -> Void) {
        if let result {
            completion(result)
        } else if let lateResult {
            DispatchQueue.global().asyncAfter(deadline: .now() + answersAfter) { completion(lateResult) }
        }
    }

    func cancel() {
        $cancels.mutate { $0 += 1 }
    }
}

extension Result where Success == InAppFormData, Failure == RequestedInappFailure {

    var failure: RequestedInappFailure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

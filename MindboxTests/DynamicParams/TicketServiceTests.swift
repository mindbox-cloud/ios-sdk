//
//  TicketServiceTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Testing
import UIKit
@testable import Mindbox

@Suite("Ticket service")
struct TicketServiceTests {

    private final class Counter {
        private let lock = NSLock()
        private var value = 0

        func increment() {
            lock.lock()
            value += 1
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private final class StateBox {
        private let lock = NSLock()
        private var state: UIApplication.State

        init(_ state: UIApplication.State) {
            self.state = state
        }

        var current: UIApplication.State {
            get {
                lock.lock()
                defer { lock.unlock() }
                return state
            }
            set {
                lock.lock()
                state = newValue
                lock.unlock()
            }
        }
    }

    private final class ClockBox {
        private let lock = NSLock()
        private var time: TimeInterval = 0

        var now: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return time
        }

        func advance(_ seconds: TimeInterval) {
            lock.lock()
            time += seconds
            lock.unlock()
        }
    }

    private func makeService(state: StateBox = StateBox(.active),
                             center: NotificationCenter = NotificationCenter(),
                             clock: ClockBox = ClockBox()) -> TicketService {
        TicketService(applicationState: { state.current }, notificationCenter: center, now: { clock.now })
    }

    private func requestWithWait(_ service: TicketService, timeout: TimeInterval = 0.3) async -> (outcome: TicketOutcome, appReturnWait: TimeInterval) {
        await withCheckedContinuation { continuation in
            service.requestTicket(timeout: timeout) { continuation.resume(returning: ($0, $1)) }
        }
    }

    private func leave(_ box: StateBox, _ center: NotificationCenter) async {
        box.current = .background
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await sleep(0.1)
    }

    private func comeBack(_ box: StateBox, _ center: NotificationCenter) {
        box.current = .active
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    private func request(_ service: TicketService, timeout: TimeInterval = 0.3) async -> TicketOutcome {
        await withCheckedContinuation { continuation in
            service.requestTicket(timeout: timeout) { continuation.resume(returning: $0) }
        }
    }

    private func sleep(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    @Test("Provider answers a ticket")
    func providerAnswersTicket() async {
        let service = makeService()
        let calls = Counter()
        service.setProvider { request in
            calls.increment()
            request.resolve("abc")
        }

        let outcome = await request(service)

        #expect(outcome == .ticket("abc"))
        #expect(calls.count == 1)
    }

    @Test("Provider answers nil")
    func providerAnswersNil() async {
        let service = makeService()
        service.setProvider { $0.resolve(nil) }

        #expect(await request(service) == .noTicket)
    }

    @Test("Provider answers an empty string")
    func providerAnswersEmpty() async {
        let service = makeService()
        service.setProvider { $0.resolve("") }

        #expect(await request(service) == .noTicket)
    }

    @Test("Provider rejects the request")
    func providerRejects() async {
        let service = makeService()
        service.setProvider { $0.reject(NSError(domain: "test", code: 1)) }

        #expect(await request(service) == .providerFailed(errorCode: "test 1"))
    }

    @Test("A rejection carries the domain and code of a private Swift error, without the unstable context or the description")
    func rejectionCarriesSwiftErrorCode() async {
        let service = makeService()
        service.setProvider { $0.reject(TicketTestError.tokenExpired(reason: "client secret")) }

        #expect(await request(service) == .providerFailed(errorCode: "MindboxTests.TicketTestError 0"))
    }

    @Test("An error code is the error's domain and code", arguments: [
        (URLError(.cannotConnectToHost) as Error, "NSURLErrorDomain -1004"),
        (NSError(domain: "com.shop.auth", code: 401, userInfo: [NSLocalizedDescriptionKey: "Refresh token expired"]), "com.shop.auth 401"),
        (TicketTestCustomError() as Error, "com.shop.ticket 42")
    ])
    func errorCodeIsDomainAndCode(_ error: Error, _ expected: String) {
        #expect(TicketService.errorCode(of: error) == expected)
    }

    @Test("A rejection after the timeout leaves a single timedOut completion")
    func lateRejectionIgnored() async {
        let service = makeService()
        service.setProvider { request in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { request.reject(TicketTestError.tokenExpired(reason: "late")) }
        }
        let calls = Counter()
        let outcomes = OutcomeBox()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            service.requestTicket(timeout: 0.05) { outcome in
                calls.increment()
                outcomes.append(outcome)
                continuation.resume()
            }
        }
        await sleep(0.3)

        #expect(calls.count == 1)
        #expect(outcomes.all == [.timedOut])
    }

    @Test("No provider gives noProvider")
    func noProvider() async {
        let service = makeService()

        #expect(await request(service) == .noProvider)
    }

    @Test("Without a provider the answer does not wait for the app to become active", arguments: [UIApplication.State.inactive, .background])
    func noProviderDoesNotWaitForActivation(state: UIApplication.State) async {
        let service = makeService(state: StateBox(state))
        let outcomes = OutcomeBox()

        service.requestTicket(timeout: 0.3, completion: outcomes.append)
        await sleep(0.1)

        #expect(outcomes.all == [.noProvider])
    }

    @Test("Provider that never answers times out not earlier than the timeout")
    func neverAnswersTimesOut() async {
        let service = makeService()
        service.setProvider { _ in }

        let start = Date()
        let outcome = await request(service, timeout: 0.1)

        #expect(outcome == .timedOut)
        #expect(Date().timeIntervalSince(start) >= 0.1)
    }

    @Test("Answer after the timeout leaves a single timedOut completion")
    func lateAnswerIgnored() async {
        let service = makeService()
        service.setProvider { request in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { request.resolve("late") }
        }
        let calls = Counter()
        let outcomes = OutcomeBox()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            service.requestTicket(timeout: 0.05) { outcome in
                calls.increment()
                outcomes.append(outcome)
                continuation.resume()
            }
        }
        await sleep(0.3)

        #expect(calls.count == 1)
        #expect(outcomes.all == [.timedOut])
    }

    @Test("Second answer is ignored")
    func secondAnswerIgnored() async {
        let service = makeService()
        service.setProvider { request in
            request.resolve("first")
            request.resolve("second")
        }
        let calls = Counter()
        let outcomes = OutcomeBox()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            service.requestTicket(timeout: 0.3) { outcome in
                calls.increment()
                outcomes.append(outcome)
                continuation.resume()
            }
        }
        await sleep(0.1)

        #expect(calls.count == 1)
        #expect(outcomes.all == [.ticket("first")])
    }

    @Test("Provider answers synchronously inside the closure")
    func synchronousAnswer() async {
        let service = makeService()
        service.setProvider { $0.resolve("sync") }

        #expect(await request(service) == .ticket("sync"))
    }

    @Test("Provider answers from another queue within the timeout")
    func asyncAnswer() async {
        let service = makeService()
        service.setProvider { request in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { request.resolve("later") }
        }

        #expect(await request(service, timeout: 0.3) == .ticket("later"))
    }

    @Test("Every request calls the provider anew")
    func providerCalledPerRequest() async {
        let service = makeService()
        let calls = Counter()
        service.setProvider { request in
            calls.increment()
            request.resolve("abc")
        }

        _ = await request(service)
        _ = await request(service)

        #expect(calls.count == 2)
    }

    @Test("The second setProvider replaces the first")
    func providerReplaced() async {
        let service = makeService()
        let first = Counter()
        let second = Counter()
        service.setProvider { request in
            first.increment()
            request.resolve("one")
        }
        service.setProvider { request in
            second.increment()
            request.resolve("two")
        }

        let outcome = await request(service)

        #expect(outcome == .ticket("two"))
        #expect(first.count == 0)
        #expect(second.count == 1)
    }

    @Test("Provider is invoked off the main thread")
    func providerOffMainThread() async {
        let service = makeService()
        let onMain = FlagBox()
        service.setProvider { request in
            onMain.set(Thread.isMainThread)
            request.resolve("abc")
        }

        _ = await request(service)

        #expect(onMain.value == false)
    }

    @Test("Inactive app waits for didBecomeActive", arguments: [UIApplication.State.inactive, .background])
    func waitsForActivation(state: UIApplication.State) async {
        let box = StateBox(state)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let calls = Counter()
        service.setProvider { request in
            calls.increment()
            request.resolve("abc")
        }

        async let outcome = request(service)
        await sleep(0.15)
        #expect(calls.count == 0)

        box.current = .active
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)

        #expect(await outcome == .ticket("abc"))
        #expect(calls.count == 1)
    }

    @Test("Timeout counts from the provider call, not from the request")
    func timeoutCountsFromProviderCall() async {
        let box = StateBox(.inactive)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        service.setProvider { $0.resolve("abc") }

        async let outcome = request(service, timeout: 0.2)
        await sleep(0.4)
        box.current = .active
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)

        #expect(await outcome == .ticket("abc"))
    }

    @Test("Going to the background during the provider call interrupts it, the provider is asked again after the return")
    func backgroundDuringProviderCall() async {
        let box = StateBox(.active)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let calls = Counter()
        service.setProvider { request in
            calls.increment()
            if calls.count == 2 { request.resolve("abc") }
        }

        async let outcome = request(service, timeout: 0.4)
        await sleep(0.1)
        await leave(box, center)
        #expect(calls.count == 1)
        comeBack(box, center)

        #expect(await outcome == .ticket("abc"))
        #expect(calls.count == 2)
    }

    @Test("The answer to a call the background interrupted is ignored")
    func answerToInterruptedCallIgnored() async {
        let box = StateBox(.active)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let first = RequestBox()
        service.setProvider { request in
            guard first.value != nil else {
                first.set(request)
                return
            }
            request.resolve("new")
        }

        async let outcome = request(service, timeout: 0.4)
        await sleep(0.1)
        await leave(box, center)
        first.value?.resolve("old")
        await sleep(0.1)
        comeBack(box, center)

        #expect(await outcome == .ticket("new"))
    }

    @Test("The timeout of a call the background interrupted does not end the request")
    func timeoutOfInterruptedCallIgnored() async {
        let box = StateBox(.active)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let calls = Counter()
        let outcomes = OutcomeBox()
        service.setProvider { request in
            calls.increment()
            if calls.count == 2 { request.resolve("abc") }
        }

        service.requestTicket(timeout: 0.2, completion: outcomes.append)
        await sleep(0.05)
        await leave(box, center)
        await sleep(0.3)
        #expect(outcomes.all.isEmpty)

        comeBack(box, center)
        await sleep(0.1)

        #expect(outcomes.all == [.ticket("abc")])
    }

    private final class HeldRequests {
        private let lock = NSLock()
        private var requests: [TicketRequest] = []

        func append(_ request: TicketRequest) {
            lock.lock()
            requests.append(request)
            lock.unlock()
        }

        var all: [TicketRequest] {
            lock.lock()
            defer { lock.unlock() }
            return requests
        }
    }

    @Test("The answer to an interrupted call does not answer the call made after the return")
    func answerToInterruptedCallDoesNotAnswerTheNextCall() async {
        let box = StateBox(.active)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let held = HeldRequests()
        let outcomes = OutcomeBox()
        service.setProvider { held.append($0) }

        service.requestTicket(timeout: 2, completion: outcomes.append)
        await sleep(0.1)
        await leave(box, center)
        comeBack(box, center)
        await sleep(0.1)
        #expect(held.all.count == 2)

        held.all.first?.resolve("old")
        await sleep(0.1)
        #expect(outcomes.all.isEmpty)

        held.all.last?.resolve("new")
        await sleep(0.1)
        #expect(outcomes.all == [.ticket("new")])
    }

    @Test("The call made after the return has a timeout of its own, the timeout of the interrupted call does not end it")
    func callAfterReturnHasItsOwnTimeout() async {
        let box = StateBox(.active)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let outcomes = OutcomeBox()
        service.setProvider { _ in }

        service.requestTicket(timeout: 1, completion: outcomes.append)
        await sleep(0.1)
        await leave(box, center)
        await sleep(0.6)
        comeBack(box, center)
        await sleep(0.6)
        #expect(outcomes.all.isEmpty)

        await sleep(0.8)
        #expect(outcomes.all == [.timedOut])
    }

    @Test("The app stays on screen: no wait for the return is reported")
    func noWaitOnScreen() async {
        let clock = ClockBox()
        let service = makeService(clock: clock)
        service.setProvider { request in
            clock.advance(2)
            request.resolve("abc")
        }

        let answer = await requestWithWait(service)

        #expect(answer.outcome == .ticket("abc"))
        #expect(answer.appReturnWait == 0)
    }

    @Test("The wait before the provider call is reported for the background and not for a system window", arguments: [
        (UIApplication.State.background, 15.0),
        (UIApplication.State.inactive, 0.0)
    ])
    func waitBeforeProviderCallReported(state: UIApplication.State, expected: TimeInterval) async {
        let box = StateBox(state)
        let center = NotificationCenter()
        let clock = ClockBox()
        let service = makeService(state: box, center: center, clock: clock)
        service.setProvider { request in
            clock.advance(2)
            request.resolve("abc")
        }

        async let answer = requestWithWait(service)
        await sleep(0.1)
        clock.advance(15)
        comeBack(box, center)

        #expect(await answer.appReturnWait == expected)
    }

    @Test("A system window followed by the background: only the background part of the wait is reported")
    func backgroundAfterSystemWindowReported() async {
        let box = StateBox(.inactive)
        let center = NotificationCenter()
        let clock = ClockBox()
        let service = makeService(state: box, center: center, clock: clock)
        service.setProvider { $0.resolve("abc") }

        async let answer = requestWithWait(service)
        await sleep(0.1)
        clock.advance(4)
        await leave(box, center)
        clock.advance(7)
        comeBack(box, center)

        #expect(await answer.outcome == .ticket("abc"))
        #expect(await answer.appReturnWait == 7)
    }

    @Test("Every wait for the return is reported, the interrupted provider call is not a part of it")
    func everyWaitReported() async {
        let box = StateBox(.background)
        let center = NotificationCenter()
        let clock = ClockBox()
        let service = makeService(state: box, center: center, clock: clock)
        let calls = Counter()
        service.setProvider { request in
            calls.increment()
            if calls.count == 2 { request.resolve("abc") }
        }

        async let answer = requestWithWait(service, timeout: 1)
        await sleep(0.1)
        clock.advance(10)
        comeBack(box, center)
        await sleep(0.1)
        clock.advance(3)
        await leave(box, center)
        clock.advance(5)
        comeBack(box, center)

        #expect(await answer.outcome == .ticket("abc"))
        #expect(await answer.appReturnWait == 15)
    }

    @Test("A second didBecomeActive does not call the provider again")
    func observerOneShot() async {
        let box = StateBox(.inactive)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let calls = Counter()
        let completions = Counter()
        service.setProvider { request in
            calls.increment()
            request.resolve("abc")
        }

        service.requestTicket(timeout: 0.3) { _ in completions.increment() }
        await sleep(0.1)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await sleep(0.3)

        #expect(calls.count == 1)
        #expect(completions.count == 1)
    }

    @Test("Cancel while waiting for didBecomeActive never calls the provider or the completion")
    func cancelWhileWaitingForActivation() async {
        let box = StateBox(.inactive)
        let center = NotificationCenter()
        let service = makeService(state: box, center: center)
        let calls = Counter()
        let completions = Counter()
        service.setProvider { request in
            calls.increment()
            request.resolve("abc")
        }

        let cancellation = service.requestTicket(timeout: 0.2) { _ in completions.increment() }
        await sleep(0.1)
        await MainActor.run { cancellation.cancel() }
        box.current = .active
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await sleep(0.4)

        #expect(calls.count == 0)
        #expect(completions.count == 0)
    }

    @Test("Cancel after the provider was called silences the answer and the timeout")
    func cancelAfterProviderCalled() async {
        let service = makeService()
        let requests = RequestBox()
        let completions = Counter()
        service.setProvider { requests.set($0) }

        let cancellation = service.requestTicket(timeout: 0.2) { _ in completions.increment() }
        while requests.value == nil { await sleep(0.01) }
        await MainActor.run { cancellation.cancel() }
        requests.value?.resolve("late")
        await sleep(0.4)

        #expect(completions.count == 0)
    }

    @Test("Cancel releases the completion while the host still holds the request")
    func cancelReleasesCompletion() async {
        let service = makeService()
        let requests = RequestBox()
        service.setProvider { requests.set($0) }

        let (cancellation, isCompletionReleased) = requestHoldingCompletion(service)
        while requests.value == nil { await sleep(0.01) }
        await MainActor.run { cancellation.cancel() }
        await sleep(0.1)

        #expect(requests.value != nil)
        #expect(isCompletionReleased())
    }

    private func requestHoldingCompletion(_ service: TicketService) -> (TicketRequestCancellation, () -> Bool) {
        let captured = Counter()
        let cancellation = service.requestTicket(timeout: 5) { _ in captured.increment() }
        return (cancellation, { [weak captured] in captured == nil })
    }

    @Test("Cancel after completion is a no-op and a double cancel is safe")
    func cancelAfterCompletion() async {
        let service = makeService()
        service.setProvider { $0.resolve("abc") }
        let completions = Counter()

        let cancellation = await withCheckedContinuation { (continuation: CheckedContinuation<TicketRequestCancellation, Never>) in
            let handle = service.requestTicket(timeout: 0.3) { _ in completions.increment() }
            continuation.resume(returning: handle)
        }
        await sleep(0.1)
        await MainActor.run {
            cancellation.cancel()
            cancellation.cancel()
        }

        #expect(completions.count == 1)
    }

    private final class ObserverCountingCenter: NotificationCenter, @unchecked Sendable {
        let added = Counter()
        let removed = Counter()

        override func addObserver(forName name: NSNotification.Name?,
                                  object obj: Any?,
                                  queue: OperationQueue?,
                                  using block: @escaping @Sendable (Notification) -> Void) -> NSObjectProtocol {
            added.increment()
            return super.addObserver(forName: name, object: obj, queue: queue, using: block)
        }

        override func removeObserver(_ observer: Any) {
            removed.increment()
            super.removeObserver(observer)
        }
    }

    @Test("A cancel off the main thread leaves no observer behind")
    func cancelOffMainLeavesNoObserver() async {
        let center = ObserverCountingCenter()
        let service = makeService(state: StateBox(.inactive), center: center)
        service.setProvider { $0.resolve("abc") }

        for _ in 0..<2000 {
            let cancellation = service.requestTicket(timeout: 1) { _ in }
            DispatchQueue.global(qos: .userInitiated).async { cancellation.cancel() }
        }
        await sleep(0.5)

        #expect(center.added.count == center.removed.count)
    }

    @Test("A request that ended leaves no observer behind", arguments: ["answered", "timedOut", "noProvider"])
    func endedRequestLeavesNoObserver(ending: String) async {
        let center = ObserverCountingCenter()
        let service = makeService(center: center)
        if ending == "answered" { service.setProvider { $0.resolve("abc") } }
        if ending == "timedOut" { service.setProvider { _ in } }

        _ = await request(service, timeout: 0.1)
        await sleep(0.1)

        #expect(center.added.count == 2)
        #expect(center.removed.count == 2)
    }

    @Test("Completion is not delivered on the main thread")
    func completionOffMainThread() async {
        let service = makeService()
        service.setProvider { $0.resolve("abc") }
        let onMain = FlagBox()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            service.requestTicket(timeout: 0.3) { _ in
                onMain.set(Thread.isMainThread)
                continuation.resume()
            }
        }

        #expect(onMain.value == false)
    }
}

private final class OutcomeBox {
    private let lock = NSLock()
    private var items = [TicketOutcome]()

    func append(_ outcome: TicketOutcome) {
        lock.lock()
        items.append(outcome)
        lock.unlock()
    }

    var all: [TicketOutcome] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private final class RequestBox {
    private let lock = NSLock()
    private var request: TicketRequest?

    func set(_ newValue: TicketRequest) {
        lock.lock()
        request = newValue
        lock.unlock()
    }

    var value: TicketRequest? {
        lock.lock()
        defer { lock.unlock() }
        return request
    }
}

private final class FlagBox {
    private let lock = NSLock()
    private var flag: Bool?

    func set(_ newValue: Bool) {
        lock.lock()
        flag = newValue
        lock.unlock()
    }

    var value: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

private enum TicketTestError: Error {
    case tokenExpired(reason: String)
}

private struct TicketTestCustomError: CustomNSError {
    static var errorDomain: String { "com.shop.ticket" }
    var errorCode: Int { 42 }
}

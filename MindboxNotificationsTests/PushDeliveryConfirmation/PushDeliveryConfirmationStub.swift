//
//  PushDeliveryConfirmationStub.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
@_spi(Internal) @testable import MindboxNotifications

final class PushDeliveryConfirmationStub: URLProtocol {

    indirect enum Answer {
        case status(Int)
        case delayedStatus(Int, after: TimeInterval)
        case redirect(to: String, status: Int = 302, after: TimeInterval = 0)
        case refusedRedirect(to: String, status: Int = 302)
        case failure(URLError.Code)
        case silence
        case sequence([Answer])
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: Answer] = [:]
    nonisolated(unsafe) private static var received: [String: [URLRequest]] = [:]

    private var timers: [Timer] = []

    static func makeHost(answering answer: Answer) -> String {
        let host = "\(UUID().uuidString.lowercased()).confirmation.test"
        lock.withLock { answers[host] = answer }
        return host
    }

    static func setAnswer(_ answer: Answer, for host: String) {
        lock.withLock { answers[host] = answer }
    }

    static func requests(to host: String) -> [URLRequest] {
        lock.withLock { received[host] ?? [] }
    }

    static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".confirmation.test") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host else { return }
        let answer = Self.lock.withLock {
            let index = Self.received[host, default: []].count
            Self.received[host, default: []].append(request)
            return Self.answers[host].map { Self.resolve($0, at: index) }
        }
        switch answer {
        case .status(let code):
            respond(url: url, code: code, headers: nil)
        case .delayedStatus(let code, let delay):
            onLoadingThread(after: delay) { [weak self] in
                self?.respond(url: url, code: code, headers: nil)
            }
        case .redirect(let location, let status, let delay):
            let original = request
            onLoadingThread(after: delay) { [weak self] in
                self?.redirect(original, to: location, status: status)
            }
        case .refusedRedirect(let location, let status):
            redirect(request, to: location, status: status)
            respond(url: url, code: status, headers: ["Location": location])
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .silence, .sequence, .none:
            break
        }
    }

    override func stopLoading() {
        timers.forEach { $0.invalidate() }
        timers.removeAll()
    }

    private func onLoadingThread(after delay: TimeInterval, _ work: @escaping () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in work() }
        RunLoop.current.add(timer, forMode: .common)
        timers.append(timer)
    }

    private static func resolve(_ answer: Answer, at index: Int) -> Answer {
        guard case .sequence(let answers) = answer, !answers.isEmpty else {
            return answer
        }
        return resolve(answers[min(index, answers.count - 1)], at: index)
    }

    private func redirect(_ original: URLRequest, to location: String, status: Int) {
        guard let url = original.url,
              let target = URL(string: location),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Location": location]) else {
            return
        }
        var redirected = URLRequest(url: target)
        if status == 307 || status == 308 {
            redirected.httpMethod = original.httpMethod
            redirected.httpBody = Self.body(of: original)
        }
        client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
    }

    private func respond(url: URL, code: Int, headers: [String: String]?) {
        guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers) else {
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension PushDeliveryConfirmationSender {
    static func stubbed(timeout: TimeInterval = PushDeliveryConfirmationSender.responseTimeout) -> PushDeliveryConfirmationSender {
        PushDeliveryConfirmationSender(
            headers: PushDeliveryConfirmationHeaders.make(),
            timeout: timeout,
            protocolClasses: [PushDeliveryConfirmationStub.self]
        )
    }
}

extension PushDeliveryConfirmationStore {
    static func temporary() -> PushDeliveryConfirmationStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PushDeliveryConfirmationTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return PushDeliveryConfirmationStore(directory: directory)
    }

    var fileNames: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    var fileExtensions: [String] {
        fileNames.map { ($0 as NSString).pathExtension }
    }
}

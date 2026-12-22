//
//  PushDeliveryConfirmation.swift
//  MindboxShared
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation

@_spi(Internal)
public struct PushDeliveryConfirmation: Equatable, Sendable {

    static let dateTimeOffsetName = "dateTimeOffset"

    public let url: URL
    public let receivedAt: Date
    public let requestIdentifier: String?

    public init(url: URL, receivedAt: Date, requestIdentifier: String? = nil) {
        self.url = url
        self.receivedAt = receivedAt
        self.requestIdentifier = requestIdentifier
    }

    public init?(deliveredUrl: String?, receivedAt: Date = Date(), requestIdentifier: String? = nil) {
        guard let deliveredUrl,
              let url = URL(string: deliveredUrl),
              Self.isAllowedAddress(url),
              URLComponents(url: url, resolvingAgainstBaseURL: false) != nil else {
            return nil
        }
        self.init(url: url, receivedAt: receivedAt, requestIdentifier: requestIdentifier)
    }

    static func isAllowedAddress(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
    }

    public func request(sentAt: Date = Date(), headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: requestURL(sentAt: sentAt))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return request
    }

    func requestURL(sentAt: Date) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let milliseconds = max(0, Int64((sentAt.timeIntervalSince(receivedAt) * 1000).rounded()))
        let offset = URLQueryItem(name: Self.dateTimeOffsetName, value: String(milliseconds))
        let otherItems = (components.percentEncodedQueryItems ?? []).filter { $0.name != Self.dateTimeOffsetName }
        components.percentEncodedQueryItems = otherItems + [offset]
        return components.url ?? url
    }
}

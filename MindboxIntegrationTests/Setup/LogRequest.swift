//
//  LogRequest.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import CryptoKit
import Foundation

struct LogRequest {
    enum Phone {
        case this
        case another
    }

    static let always = (from: "2001-01-01T00:00:00", to: "2100-01-01T00:00:00")

    let id: String
    var phone = Phone.this
    var from = always.from
    var to = always.to
}

struct LogAnswer {
    let id: String?
    let status: String?
    let lines: [String]
    let size: Int

    init(_ request: ServerRequest) {
        id = request.body["requestId"] as? String
        status = request.body["status"] as? String
        lines = request.body["content"] as? [String] ?? []
        size = request.size
    }
}

extension App {
    func answers(to requests: [LogRequest], count: Int? = nil) async throws -> [LogAnswer] {
        let deviceUUID = try await server.operation("MobilePush.ApplicationInstalled").deviceUUID ?? ""
        let answered = server.operations("MobileSdk.Logs").count
        server.answer(endpoint, with: Self.config(asking: requests, deviceUUID: deviceUUID))
        try await relaunch()
        becomeActive()
        let answers = try await server.operations("MobileSdk.Logs", count: answered + (count ?? requests.count))
        return answers.dropFirst(answered).map(LogAnswer.init).sorted { $0.id ?? "" < $1.id ?? "" }
    }

    private static func config(asking requests: [LogRequest], deviceUUID: String) -> String {
        let inOldFormat = #"{"requestId": "old", "deviceUUID": "\#(deviceUUID)", "from": "2001-01-01T00:00:00", "to": "2100-01-01T00:00:00"}"#
        let entries = requests.map { request in
            let owner = request.phone == .this ? deviceUUID.lowercased() : "another phone"
            let target = Insecure.MD5.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
            return #"{"requestId": "\#(request.id)", "target": "\#(target)", "from": "\#(request.from)", "to": "\#(request.to)"}"#
        }
        return #"{"monitoring": {"logs": [\#(([inOldFormat] + entries).joined(separator: ", "))]}}"#
    }
}

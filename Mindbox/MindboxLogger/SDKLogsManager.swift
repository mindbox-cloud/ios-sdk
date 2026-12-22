//
//  SDKLogsManager.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 15.02.2023.
//

import Foundation
import os
@_spi(Internal)
import MindboxLogger

protocol SDKLogsManagerProtocol {
    func sendLogs(logs: [Monitoring.Logs])
}

class SDKLogsManager: SDKLogsManagerProtocol {

    private enum Constants {
        static let logsSizeLimit = 800000
    }

    private let persistenceStorage: PersistenceStorage
    private let eventRepository: EventRepository
    private let signposter = OSSignposter(logHandle: OSLog(subsystem: "cloud.Mindbox", category: .dynamicTracing))

    init(persistenceStorage: PersistenceStorage,
         eventRepository: EventRepository) {
        self.persistenceStorage = persistenceStorage
        self.eventRepository = eventRepository
    }

    func sendLogs(logs: [Monitoring.Logs]) {
        guard !logs.isEmpty else { return }
        guard let deviceUUID = persistenceStorage.deviceUUID, !deviceUUID.isEmpty else {
            Logger.common(message: "[SDKLogs] Skip monitoring logs: deviceUUID is missing", level: .error, category: .general)
            return
        }
        let deviceTarget = MD5Hash(deviceUUID: deviceUUID)
        var handledLogsRequestIds = persistenceStorage.handledlogRequestIds ?? []
        for log in logs {
            guard !handledLogsRequestIds.contains(log.requestId) else {
                Logger.common(message: "[SDKLogs] Skip request \(log.requestId): already handled", level: .debug, category: .general)
                continue
            }
            guard deviceTarget == MD5Hash(hex: log.target) else {
                Logger.common(message: "[SDKLogs] Skip request \(log.requestId): target \(log.target) doesn't match device target \(deviceTarget.hex)", level: .debug, category: .general)
                continue
            }
            handledLogsRequestIds.append(log.requestId)
            let body = getBody(for: log)
            let event = Event(type: .sdkLogs, body: BodyEncoder(encodable: body).body)
            Logger.common(message: "[SDKLogs] Sending logs for request \(log.requestId), period \(log.from) – \(log.to), status: \(body.status), lines: \(body.content.count)", level: .info, category: .general)
            eventRepository.send(event: event) { result in
                if case let .failure(error) = result {
                    Logger.common(message: "[SDKLogs] Sending logs for request \(log.requestId) failed: \(error.localizedDescription)", level: .error, category: .general)
                }
            }
        }

        self.persistenceStorage.handledlogRequestIds = handledLogsRequestIds
    }

    private func getBody(for log: Monitoring.Logs) -> SDKLogsRequest {
        guard let from = log.from.toDate(withFormat: .utc),
              let to = log.to.toDate(withFormat: .utc) else {
            return getFailureBody("malformed dates from: \"\(log.from)\", to: \"\(log.to)\"", requestID: log.requestId)
        }
        do {
            return try getBody(from: from, to: to, requestID: log.requestId)
        } catch {
            return getFailureBody(error.localizedDescription, requestID: log.requestId)
        }
    }

    private func getFailureBody(_ reason: String, requestID: String) -> SDKLogsRequest {
        Logger.common(message: "[SDKLogs] Failed to build logs body for request \(requestID): \(reason)", level: .error, category: .general)
        return SDKLogsRequest(status: SDKLogsStatus.failed(reason: reason).value, requestId: requestID, content: [])
    }

    private func getBody(from: Date, to: Date, requestID: String) throws -> SDKLogsRequest {
        let interval = signposter.beginInterval("log.export")
        defer { signposter.endInterval("log.export", interval) }
        let export = try MBLogStore.shared.export(from: from, to: to, byteLimit: Constants.logsSizeLimit)
        return getBody(export, from: from, to: to, requestID: requestID)
    }

    func getBody(_ export: LogExport, from: Date, to: Date, requestID: String) -> SDKLogsRequest {
        SDKLogsRequest(
            status: getStatus(export, from: from, to: to).value,
            requestId: requestID,
            content: export.lines + [export.dropReport].compactMap { $0 }
        )
    }

    func getStatus(_ export: LogExport, from: Date, to: Date) -> SDKLogsStatus {
        if let first = export.firstLogTime, first > to {
            return .elderLog(date: first.toString(withFormat: .utc))
        } else if let last = export.lastLogTime, last < from {
            return .latestLog(date: last.toString(withFormat: .utc))
        } else if export.isTruncated {
            return .largeSize
        } else if export.lines.isEmpty {
            return .noData
        }

        return .ok
    }
}

//
//  NotificationService.swift
//  MindboxNotifications
//
//  Created by Sergei Semko on 8/12/24.
//  Copyright © 2024 Mindbox. All rights reserved.
//

import Foundation
import UserNotifications
#if SWIFT_PACKAGE
@_spi(Internal)
import MindboxShared
#endif

public protocol MindboxNotificationServiceProtocol: MindboxPushNotificationProtocol {

    var contentHandler: ((UNNotificationContent) -> Void)? { get set }
    var bestAttemptContent: UNMutableNotificationContent? { get set }

    /// Call this method in `didReceive(_ request, withContentHandler)` of `NotificationService`
    func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    )

    /// Call this method in `serviceExtensionTimeWillExpire()` of `NotificationService`
    func serviceExtensionTimeWillExpire()

    /// Writes a line to the log. This method does not confirm the delivery of the notification.
    /// Use `pushDelivered(_:completion:)` in a custom `NotificationService`.
    @available(*, deprecated, message: "pushDelivered(_:) does not confirm the delivery. Use pushDelivered(_:completion:)")
    func pushDelivered(_ request: UNNotificationRequest)

    /// Confirms the delivery of a Mindbox push notification.
    ///
    /// Call it in `didReceive(_:withContentHandler:)` of your own `NotificationService`
    /// and show the notification in `completion`:
    ///
    ///     mindboxService.pushDelivered(request) {
    ///         contentHandler(request.content)
    ///     }
    ///
    /// `completion` is called once, within about 9 seconds.
    func pushDelivered(_ request: UNNotificationRequest, completion: @escaping () -> Void)
}

// MARK: - MindboxNotificationServiceProtocol

extension MindboxNotificationService: MindboxNotificationServiceProtocol {

    /// Call this method in `didReceive(_ request, withContentHandler)` of `NotificationService`
    public func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        bestAttemptContent = (request.content.mutableCopy() as? UNMutableNotificationContent)
        guard let bestAttemptContent = bestAttemptContent else {
            return
        }

        logPushDelivered(request)

        let payload = parse(request: request)
        let imageURL = payload?.withImageURL?.imageUrl.flatMap(makeImageURL)
        let delivery = startDeliveryConfirmation(for: request)

        guard delivery != nil || imageURL != nil else {
            proceedFinalStage(bestAttemptContent)
            return
        }

        let pending = DispatchGroup()

        if let delivery {
            pending.enter()
            Task {
                await delivery.value
                pending.leave()
            }
        }

        if let imageURL {
            pending.enter()
            downloadImage(with: imageURL) {
                pending.leave()
            }
        }

        pending.notify(queue: .global(qos: .userInitiated)) {
            self.proceedFinalStage(bestAttemptContent)
        }
    }

    /// Call this method in `serviceExtensionTimeWillExpire()` of `NotificationService`
    public func serviceExtensionTimeWillExpire() {
        if let bestAttemptContent = bestAttemptContent {
            proceedFinalStage(bestAttemptContent)
        }
    }

    /// Writes a line to the log. This method does not confirm the delivery of the notification.
    /// Use `pushDelivered(_:completion:)` in a custom `NotificationService`.
    @available(*, deprecated, message: "pushDelivered(_:) does not confirm the delivery. Use pushDelivered(_:completion:)")
    public func pushDelivered(_ request: UNNotificationRequest) {
        logPushDelivered(request)
    }

    /// Confirms the delivery of a Mindbox push notification.
    ///
    /// Call it in `didReceive(_:withContentHandler:)` of your own `NotificationService`
    /// and show the notification in `completion`:
    ///
    ///     mindboxService.pushDelivered(request) {
    ///         contentHandler(request.content)
    ///     }
    ///
    /// `completion` is called once, within about 9 seconds.
    public func pushDelivered(_ request: UNNotificationRequest, completion: @escaping () -> Void) {
        print("[NotificationService] pushDelivered(_:completion:), request id: \(request.identifier)")
        guard let delivery = startDeliveryConfirmation(for: request) else {
            completion()
            return
        }
        Task {
            await delivery.value
            completion()
        }
    }
}

extension MindboxNotificationService {
    func startDeliveryConfirmation(for request: UNNotificationRequest) -> Task<Void, Never>? {
        let deliveredUrl = parse(request: request)?.withCallbacks?.callbacks?.deliveredUrl
        guard let confirmation = PushDeliveryConfirmation(deliveredUrl: deliveredUrl, requestIdentifier: request.identifier) else {
            return nil
        }
        let key = "\(request.identifier)\n\(confirmation.url.absoluteString)"
        return deliveryRegistry.task(for: key) {
            deliveryConfirmer.start(confirmation)
        }
    }
}

// MARK: Private methods for MindboxNotificationServiceProtocol

private extension MindboxNotificationService {
    func logPushDelivered(_ request: UNNotificationRequest) {
        let message = "[NotificationService] pushDelivered(_:), request id: \(request.identifier)"
        print(message)
    }

    func makeImageURL(from link: String) -> URL? {
        let escapedPercentOfReadyCode = "%25(?=[0-9A-Fa-f]{2})"
        let escapedLink = link
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: escapedPercentOfReadyCode, with: "%", options: .regularExpression)
        return escapedLink.flatMap { URL(string: $0) }
    }

    func downloadImage(with url: URL, completion: @escaping () -> Void) {
        URLSession.shared.downloadTask(with: url) { [weak self] downloadedFile, _, _ in
            defer { completion() }
            guard let self = self,
                  let downloadedFile = downloadedFile else {
                return
            }

            if let attachment = self.makeAttachment(movingImageAt: downloadedFile) {
                self.bestAttemptContent?.attachments = [attachment]
            }
        }.resume()
    }

    func makeAttachment(movingImageAt downloadedFile: URL) -> UNNotificationAttachment? {
        let name = UUID().uuidString
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = url.appendingPathComponent(ProcessInfo.processInfo.globallyUniqueString, isDirectory: true)
        do {
            guard let signature = try FileHandle(forReadingFrom: downloadedFile).read(upToCount: ImageFormat.signatureLength),
                  let format = ImageFormat(signature) else {
                return nil
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            let fileURL = directory.appendingPathComponent(name, isDirectory: true).appendingPathExtension(format.extension)
            try FileManager.default.moveItem(at: downloadedFile, to: fileURL)
            return try UNNotificationAttachment(identifier: name, url: fileURL, options: format.attachmentOptions)
        } catch {
            return nil
        }
    }

    func proceedFinalStage(_ bestAttemptContent: UNMutableNotificationContent) {
        bestAttemptContent.categoryIdentifier = Constants.categoryIdentifier
        contentHandler?(bestAttemptContent)
    }
}

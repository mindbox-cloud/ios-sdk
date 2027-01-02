//
//  NotificationContent.swift
//  MindboxNotifications
//
//  Created by Sergei Semko on 8/12/24.
//  Copyright © 2024 Mindbox. All rights reserved.
//

import Foundation
import ImageIO
import UIKit
import UserNotifications
import UserNotificationsUI

public protocol MindboxNotificationContentProtocol: MindboxPushNotificationProtocol {

    /// Call this method in `didReceive(_ notification: UNNotification)` of `NotificationViewController`
    func didReceive(
        notification: UNNotification,
        viewController: UIViewController,
        extensionContext: NSExtensionContext?
    )
}

// MARK: - MindboxNotificationContentProtocol

extension MindboxNotificationService: MindboxNotificationContentProtocol {

    /// Call this method in `didReceive(_ notification: UNNotification)` of `NotificationViewController`
    public func didReceive(notification: UNNotification, viewController: UIViewController, extensionContext: NSExtensionContext?) {
        let requestIdentifier = notification.request.identifier
        let isAnotherPushOfThread = self.viewController === viewController && openRequestIdentifier != requestIdentifier
        if isAnotherPushOfThread {
            return
        }
        openRequestIdentifier = requestIdentifier
        context = extensionContext
        self.viewController = viewController

        createContent(for: notification, extensionContext: extensionContext)
    }
}

// MARK: Private methods for MindboxNotificationContentProtocol

private extension MindboxNotificationService {

    static let maxAnimatedPixelCount: CGFloat = 1920 * 1080

    static func maxShownPixelCount(of format: ImageFormat?) -> CGFloat {
        switch format {
        case .gif, .stillWebP:
            return 3600 * 3600
        case .animatedWebP:
            return 2400 * 2400
        case .png, .jpg, nil:
            return .infinity
        }
    }

    func createContent(for notification: UNNotification, extensionContext: NSExtensionContext?) {
        pushImageView?.removeFromSuperview()
        let request = notification.request
        guard let payload = parse(request: request) else {
            return
        }

        if let attachment = notification.request.content.attachments.first,
           attachment.url.startAccessingSecurityScopedResource() {
            defer {
                attachment.url.stopAccessingSecurityScopedResource()
            }
            createImageView(with: attachment.url.path, view: viewController?.view)
        }
        createActions(with: payload, context: context)
    }

    func createActions(with payload: Payload, context: NSExtensionContext?) {
        guard let context = context, let buttons = payload.withButton?.buttons else {
            let message = "[NotificationContent] Failed to create actions. payload: \(payload), context: \(String(describing: context)), payload.withButton?.buttons: \(String(describing: payload.withButton?.buttons))"
            return
        }
        let actions = buttons.map { button in
            UNNotificationAction(
                identifier: button.uniqueKey,
                title: button.text,
                options: [.foreground]
            )
        }

        if #available(iOS 12.0, *) {
            context.notificationActions = []
            actions.forEach {
                context.notificationActions.append($0)
            }
        }
    }

    func createImageView(with imagePath: String, view: UIView?) {
        guard let view = view,
              let data = try? Data(contentsOf: URL(fileURLWithPath: imagePath), options: .mappedIfSafe) else {
            return
        }

        let image = UIImage(data: data)
        let imageHeight = image?.size.height ?? 0
        let imageWidth = image?.size.width ?? 0
        let pixelCount = imageWidth * imageHeight
        let format = ImageFormat(data)

        guard pixelCount <= Self.maxShownPixelCount(of: format) else {
            return
        }

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        pushImageView = imageView

        let imageRatio = (imageWidth > 0) ? imageHeight / imageWidth : 0
        let imageViewHeight = view.bounds.width * imageRatio

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            imageView.heightAnchor.constraint(lessThanOrEqualToConstant: imageViewHeight)
        ])

        if format?.isAnimation == true, pixelCount <= Self.maxAnimatedPixelCount, isAnimatedImagesEnabled() {
            animateFrames(of: data, in: imageView)
        }
    }

    func animateFrames(of animationData: Data, in imageView: UIImageView) {
        CGAnimateImageDataWithBlock(animationData as CFData, finiteLoopOptions(for: animationData)) { [weak imageView] _, frame, stop in
            guard let imageView else {
                stop.pointee = true
                return
            }
            imageView.image = UIImage(cgImage: frame).redrawnIntoOwnBitmap()
        }
    }

    func finiteLoopOptions(for animationData: Data) -> CFDictionary? {
        guard let source = CGImageSourceCreateWithData(animationData as CFData, nil),
              let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
              let loopCount = fileLoopCount(in: properties),
              loopCount > 0 else {
            return nil
        }
        return [kCGImageAnimationLoopCount: loopCount] as CFDictionary
    }

    func fileLoopCount(in properties: [CFString: Any]) -> Int? {
        let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let webP = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        return gif?[kCGImagePropertyGIFLoopCount] as? Int ?? webP?[kCGImagePropertyWebPLoopCount] as? Int
    }
}

private extension UIImage {
    func redrawnIntoOwnBitmap() -> UIImage {
        UIGraphicsImageRenderer(size: size, format: imageRendererFormat).image { _ in
            draw(at: .zero)
        }
    }
}

//
//  ImageFormat.swift
//  MindboxNotifications
//
//  Created by Ihor Kandaurov on 22.06.2021.
//  Copyright © 2021 Mindbox. All rights reserved.
//

import Foundation
import UserNotifications

enum ImageFormat {
    case png, jpg, gif, stillWebP, animatedWebP

    static let signatureLength = 21

    init?(_ data: Data) {
        if let type = ImageFormat.get(from: data) {
            self = type
        } else {
            return nil
        }
    }

    var isAnimation: Bool {
        switch self {
        case .gif, .animatedWebP:
            return true
        case .png, .jpg, .stillWebP:
            return false
        }
    }

    var `extension`: String {
        switch self {
        case .png, .stillWebP:
            return "png"
        case .jpg:
            return "jpg"
        case .gif, .animatedWebP:
            return "gif"
        }
    }

    var attachmentOptions: [AnyHashable: Any]? {
        return isAnimation ? [UNNotificationAttachmentOptionsThumbnailTimeKey: 0] : nil
    }
}

extension ImageFormat {
    static func get(from data: Data) -> ImageFormat? {
        guard let firstByte = data.first else {
            return nil
        }
        switch firstByte {
        case 0x89:
            return .png
        case 0xFF:
            return .jpg
        case 0x47:
            return .gif
        case 0x52:
            return webP(from: data)
        default:
            return nil
        }
    }

    private static func webP(from data: Data) -> ImageFormat? {
        let signature = [UInt8](data.prefix(signatureLength))
        guard signature.count == signatureLength,
              signature[0..<4].elementsEqual("RIFF".utf8),
              signature[8..<12].elementsEqual("WEBP".utf8) else {
            return nil
        }
        let animationFlag: UInt8 = 0x02
        let isAnimated = signature[12..<16].elementsEqual("VP8X".utf8) && signature[20] & animationFlag != 0
        return isAnimated ? .animatedWebP : .stillWebP
    }
}

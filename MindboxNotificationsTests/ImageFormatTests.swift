//
//  ImageFormatTests.swift
//  MindboxNotificationsTests
//
//  Created by Sergei Semko on 6/16/26.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@testable import MindboxNotifications

@Suite("ImageFormat", .tags(.notifications, .imageFormat))
struct ImageFormatTests {

    @Test("Detects the format from the leading magic byte", arguments: [
        UInt8(0x89): ImageFormat.png,
        0xFF: .jpg,
        0x47: .gif
    ])
    func detectsFormatFromFirstByte(firstByte: UInt8, expected: ImageFormat) {
        let data = Data([firstByte, 0x00, 0x01])
        #expect(ImageFormat(data) == expected)
        #expect(ImageFormat.get(from: data) == expected)
    }

    @Test("Returns nil for an unrecognized leading byte", arguments: [
        UInt8(0x00), 0x42, 0x7F, 0xAB, 0xCC
    ])
    func returnsNilForUnknownByte(firstByte: UInt8) {
        let data = Data([firstByte, 0x10])
        #expect(ImageFormat(data) == nil)
        #expect(ImageFormat.get(from: data) == nil)
    }

    @Test("Returns nil for empty data")
    func returnsNilForEmptyData() {
        #expect(ImageFormat(Data()) == nil)
        #expect(ImageFormat.get(from: Data()) == nil)
    }

    @Test("Only the first byte determines the format")
    func onlyFirstByteMatters() {
        #expect(ImageFormat(Data([0x89, 0xFF, 0x47, 0x00])) == .png)
    }

    @Test("A WebP is animated only when its extended header has the animation flag", arguments: [
        (container: "WEBP", chunk: "VP8X", flags: 0x02, expected: .animatedWebP),
        (container: "WEBP", chunk: "VP8X", flags: 0x12, expected: .animatedWebP),
        (container: "WEBP", chunk: "VP8X", flags: 0x10, expected: .stillWebP),
        (container: "WEBP", chunk: "VP8L", flags: 0x02, expected: .stillWebP),
        (container: "WAVE", chunk: "fmt ", flags: 0x02, expected: nil)
    ] as [(container: String, chunk: String, flags: UInt8, expected: ImageFormat?)])
    func detectsAnimatedWebP(container: String, chunk: String, flags: UInt8, expected: ImageFormat?) {
        let size: [UInt8] = [0, 0, 0, 0]
        let data = Data(Array("RIFF".utf8) + size + Array(container.utf8) + Array(chunk.utf8) + size + [flags])

        #expect(ImageFormat(data) == expected)
    }

    @Test("A WebP gets the extension of a format iOS accepts in a push, because iOS refuses its own", arguments: [
        ImageFormat.png: "png",
        .jpg: "jpg",
        .gif: "gif",
        .stillWebP: "png",
        .animatedWebP: "gif"
    ])
    func extensionIsAcceptedByNotifications(format: ImageFormat, expected: String) {
        #expect(format.extension == expected)
    }
}

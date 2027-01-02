//
//  IntegrationFrameworkHeaderTests.swift
//  MindboxTests
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Integration framework header")
struct IntegrationFrameworkHeaderTests {

    private static let xcodeVersion = "9.8.7"
    private static let nativeValue = "native; xcode/9.8.7"
    private static let wrapperValue = "flutter/3.47.8; mindbox-flutter/2.16.0"

    @Test("Header matches the vector table shared with Android", arguments: [
        (nil, nativeValue),
        ("", nativeValue),
        ("   ", nativeValue),
        (wrapperValue, wrapperValue),
        (String(repeating: "a", count: 128), String(repeating: "a", count: 128)),
        (String(repeating: "a", count: 129), "invalid"),
        ("react-native/0.85.0\nX: y", "invalid"),
        ("флаттер/1.0", "invalid"),
        ("flutter/3.47.8, mindbox-flutter/2.16.0", "invalid"),
        ("native", nativeValue),
        ("invalid", "invalid"),
        ("flutter/3.47.8\n", "invalid"),
        ("flutter/3.47.8\t", "invalid"),
        ("flutter/3.47.8\r\n", "invalid"),
        ("flutter/3.47.8\u{85}", "invalid"),
        ("\n", "invalid"),
        ("\t", "invalid"),
        ("\r\n", "invalid"),
        ("\u{85}", "invalid"),
        ("flutter/3.47.8\0", "invalid"),
        ("a\u{301}", "invalid"),
        ("\u{212A}otlin/2.1.20", "invalid"),
        ("flutter/\u{FF13}.47.8", "invalid")
    ] as [(String?, String)])
    func vectorTable(wrapperValue: String?, expected: String) {
        #expect(IntegrationFrameworkHeader.value(wrapperValue: wrapperValue, xcodeVersion: Self.xcodeVersion) == expected)
    }

    @Test("Every allowed character is sent unchanged")
    func allowedCharactersPass() {
        let value = "ABCxyz019 ._+-/;"

        #expect(IntegrationFrameworkHeader.value(wrapperValue: value, xcodeVersion: Self.xcodeVersion) == value)
    }

    @Test("Xcode version is read from the DTXcode value of the app", arguments: [
        ("0941", "9.4.1"),
        ("1170", "11.7.0"),
        ("1640", "16.4.0"),
        ("2601", "26.0.1"),
        ("2611", "26.1.1"),
        ("2620", "26.2.0"),
        ("2650", "26.5.0"),
        ("2700", "27.0.0")
    ])
    func xcodeVersionFromDTXcode(rawValue: String, expected: String) {
        #expect(IntegrationFrameworkHeader.xcodeVersion(fromDTXcode: rawValue) == expected)
    }

    @Test("Missing or malformed DTXcode gives unknown")
    func malformedDTXcodeIsUnknown() {
        let malformed: [Any?] = [nil, "", "26", "26.5", "abcd", "26a0", "٢٦٥٠", 2650]

        for rawValue in malformed {
            #expect(IntegrationFrameworkHeader.xcodeVersion(fromDTXcode: rawValue) == "unknown", "DTXcode <\(String(describing: rawValue))>")
        }
    }
}

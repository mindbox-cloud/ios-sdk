//
//  PartsBuiltOnDemandTests.swift
//  MindboxTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import MindboxLogger
@testable import Mindbox

@MainActor
@Suite("Parts of the SDK that its start does not build", .tags(.dependencyInjection))
struct PartsBuiltOnDemandTests {
    private static let parts: [(isNeededFor: String, isThere: () -> Bool)] = [
        ("any in-app config", { DI.inject(ABTestValidator.self) != nil }),
        ("the group of the phone in an A/B test", { DI.inject(ABTestDeviceMixer.self) != nil }),
        ("an in-app for a region", { DI.inject(GeoServiceProtocol.self) != nil }),
        ("an in-app with a picture", { DI.inject(VariantImageUrlExtractorServiceProtocol.self) != nil }),
        ("an embedded block", { DI.inject(EmbeddedBlockContentProviderMaking.self) != nil }),
        ("the height of an embedded block", { DI.inject(EmbeddedBlockPlaceRemembering.self) != nil }),
        ("the start of a page", { DI.inject(SystemInfoProvider.self) != nil }),
        ("the saved state of a page", { DI.inject(WebViewLocalStateStorageProtocol.self) != nil }),
        ("the vibration a page asks for", { DI.inject(HapticServiceProtocol.self) != nil }),
        ("the shake a page waits for", { DI.inject(MotionServiceProtocol.self) != nil }),
        ("the permission for notifications asked by a page or an in-app", {
            DI.inject(PermissionHandlerRegistryProtocol.self)?.handler(for: .pushNotifications) != nil
        }),
        ("an in-app shown after an operation", { DI.inject(InappMessageEventSender.self) != nil }),
        ("the logs the server asks for", { DI.inject(SDKLogsManagerProtocol.self) != nil }),
        ("the background refresh", { DI.inject(CheckNotifWork.self) != nil })
    ]

    @Test("Nothing that an in-app, an embedded block, a page or a background refresh needs is missing")
    func nothingIsMissing() {
        withPartsOfTheSDK {
            #expect(Self.parts.filter { !$0.isThere() }.map(\.isNeededFor) == [])
        }
    }

    @Test("Two pages open at once do not take the shake and the vibration from each other")
    func pagesDoNotShareShakeAndVibration() throws {
        try withPartsOfTheSDK {
            let shakes = try [DI.inject(MotionServiceProtocol.self), DI.inject(MotionServiceProtocol.self)].map { try #require($0) as AnyObject }
            let vibrations = try [DI.inject(HapticServiceProtocol.self), DI.inject(HapticServiceProtocol.self)].map { try #require($0) as AnyObject }

            #expect(shakes[0] !== shakes[1])
            #expect(vibrations[0] !== vibrations[1])
        }
    }

    private func withPartsOfTheSDK(_ body: () throws -> Void) rethrows {
        let (mode, defaults, appGroup) = (MBInject.mode, MBPersistenceStorage.defaults, MBPersistentContainer.applicationGroupIdentifier)
        MBInject.mode = .standard
        defer {
            DI.inject(TimerManager.self)?.invalidate()
            MBInject.mode = mode
            MBPersistenceStorage.defaults = defaults
            MBPersistentContainer.applicationGroupIdentifier = appGroup
        }
        try body()
    }
}

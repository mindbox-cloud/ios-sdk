//
//  EmbeddedBlockResolution+Collapse.swift
//  Mindbox
//
//  Created by Sergei Semko on 09.10.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation

extension EmbeddedBlockResolution {

    var isDynamicParamsFailure: Bool {
        if case .failure(let failure) = self { return failure.reason == .dynamicParamsLoadingFailed }
        return false
    }

    var collapse: (state: EmbeddedBlockState, reason: String)? {
        switch self {
        case .content:
            return nil
        case .empty:
            return (.empty, "the place came out empty — collapsing")
        case .failure(let failure):
            return (.failed(failure.hostReason ?? MindboxEmbeddedBlockFailReason(failure.reason)), "\(failure.details) — failing")
        case .configUnavailable:
            return (.failed(MindboxEmbeddedBlockFailReason(.waitBudgetExceeded)), "the SDK has no config to answer with — failing")
        case .targetingUnavailable:
            return (.uncheckable, "the place could not be checked — collapsing, keeping its memory")
        }
    }
}

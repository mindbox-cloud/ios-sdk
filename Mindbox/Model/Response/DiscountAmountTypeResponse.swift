//
//  DiscountAmountTypeResponse.swift
//  Mindbox
//
//  Created by lbr on 08.06.2021.
//  Copyright © 2021 Mindbox. All rights reserved.
//

import Foundation
import MindboxLogger

public enum DiscountAmountTypeResponse: String, UnknownCodable, Sendable {
    case percent = "Percent"
    case absolute = "Absolute"
    case unknown
}

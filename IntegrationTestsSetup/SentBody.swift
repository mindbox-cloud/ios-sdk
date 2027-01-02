//
//  SentBody.swift
//  IntegrationTestsSetup
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation

extension URLRequest {
    var sentBody: Data {
        var data = httpBody ?? Data()
        if let stream = httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(buffer, count: count)
            }
        }
        return data
    }
}

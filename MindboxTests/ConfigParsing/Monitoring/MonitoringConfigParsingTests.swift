//
//  MonitoringConfigParsingTests.swift
//  MindboxTests
//
//  Copyright © 2024 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Log requests in the config")
struct MonitoringConfigParsingTests {
    @Test("A broken request does not take the next one with it", arguments: [
        #"{"target": "a", "from": "b", "to": "c"}"#,
        #"{"requestId": "broken", "deviceUUID": "a", "from": "b", "to": "c"}"#,
        #"{"requestId": "broken", "target": "a", "to": "c"}"#,
        #"{"requestId": "broken", "target": "a", "from": "b"}"#,
        #"{"requestId": 1, "target": "a", "from": "b", "to": "c"}"#,
        #"{"requestId": "broken", "target": "a", "from": {}, "to": "c"}"#,
        #"[1, {"requestId": "broken"}]"#,
        #""broken""#,
        "null"
    ])
    func brokenRequestIsSkipped(broken: String) throws {
        let whole = #"{"requestId": "whole", "deviceUUID": "old", "target": "a", "from": "b", "to": "c"}"#

        let monitoring = try JSONDecoder().decode(Monitoring.self, from: Data(#"{"logs": [\#(broken), \#(whole), \#(broken)]}"#.utf8))

        #expect(monitoring.logs.elements == [Monitoring.Logs(requestId: "whole", target: "a", from: "b", to: "c")])
    }
}

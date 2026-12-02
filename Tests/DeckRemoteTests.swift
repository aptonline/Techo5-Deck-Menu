import Foundation

private struct TestFailure: Error {
    let message: String
}

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw TestFailure(message: message) }
}

private let fixture = Data("""
{
  "cols": 3, "rows": 2,
  "pages": [
    {"buttons": [
      {"label":"Shortcut","action":"pc_keys","computer":"Studio"},
      {},
      {"action":"pc_type","computer":"Studio","icon":"keyboard"},
      {"action":"pc_run","computer":"Studio","color":"red"},
      {"action":"future_action","metadata":{"choices":[1,true,"x"]}}
    ]}
  ],
  "computers": [{"name":"Studio","connected":true,"apps":["Safari","QuickTime Player"]}],
  "actions": [
    {"id":"","label":"Empty","api":true},
    {"id":"pc_open","label":"Open app","api":true},
    {"id":"obs_scene","label":"Switch scene","api":true},
    {"id":"pc_keys","label":"Press keys","api":false},
    {"id":"pc_type","label":"Type text","api":false},
    {"id":"pc_run","label":"Run script","api":false}
  ],
  "colors": ["","red"],
  "limits": {"pages_max":10,"text_max":256,"value_max":4096}
}
""".utf8)

private final class DeckFixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (Int, Data))?

    static func respond(using handler: @escaping (URLRequest) throws -> (Int, Data)) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        do {
            guard let handler else { throw TestFailure(message: "Missing fixture handler") }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@main
private struct DeckRemoteTests {
    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeckFixtureProtocol.self]
        let remote = try DeckRemote(address: "echo-show.local", key: "fixture-key",
                                    session: URLSession(configuration: configuration))
        try testSigning(remote)
        try testSetupURL()
        try testReordering()
        try testKeyboardReordering()
        try testPageArchive()
        try await testSave(remote)
        try await testShrunkGrid(remote)
        try await testDelete(remote)
        try await testServerError(remote)
        print("Deck remote tests passed")
    }

    private static func testSetupURL() throws {
        let defaultPort = try DeckRemote.setupURL(for: " 192.168.1.20 ")
        try expect(defaultPort.absoluteString == "http://192.168.1.20:8181/setup", "Wrong setup URL")
        let customPort = try DeckRemote.setupURL(for: "https://echo-show.local:8443")
        try expect(customPort.absoluteString == "https://echo-show.local:8443/setup", "Setup URL lost its scheme or port")
        do {
            _ = try DeckRemote.setupURL(for: "http://echo-show.local/api/v1")
            throw TestFailure(message: "Accepted an address containing an API path")
        } catch DeckRemoteError.address {}
    }

    private static func testSigning(_ remote: DeckRemote) throws {
        let vectors: [(String, String, Data?, String)] = [
            ("GET", "/api/v1/deck", nil, "5270deddd2cd2bf914584fbd6233a7902c04a8152c14edc56959a4e6d09fd4b8"),
            ("PUT", "/api/v1/deck/pages/0", Data("[{}]".utf8), "5d391ed53e4251d492be1f35349205e3c61d27504fa460091dff82e22aa8fa03"),
            ("DELETE", "/api/v1/deck/pages/1", nil, "cba8e19a6d36ea9291852c93da71dd6f19cfc25a3010809a8903887607f412d8")
        ]
        for (method, path, body, signature) in vectors {
            let request = remote.request(method, path: path, body: body,
                                         timestamp: 1_700_000_000, nonce: "00112233445566778899aabb")
            try expect(request.url?.absoluteString == "http://echo-show.local:8181" + path, "Unexpected URL")
            try expect(request.httpMethod == method && request.httpBody == body, "Unexpected request content")
            try expect(request.value(forHTTPHeaderField: "X-Techo5-Remote") ==
                       "v1 1700000000 00112233445566778899aabb " + signature, "Incorrect signature for " + method)
        }
    }

    private static func testReordering() throws {
        let deck = try RemoteDeck(data: fixture)
        var buttons = deck.pages[0]
        buttons[1].changeAction(to: "pc_open")
        buttons[1]["computer"] = "Studio"
        buttons[1]["value"] = "Safari"
        let app = buttons[1]

        try expect(!deck.reorder(&buttons, from: 1, to: 0), "Dropped onto a protected slot")
        try expect(!deck.reorder(&buttons, from: 3, to: 5), "Moved a protected button")
        try expect(!deck.reorder(&buttons, from: 1, to: 4), "Dropped onto an unrecognized button")
        try expect(!deck.reorder(&buttons, from: 5, to: 1), "Moved an empty slot")
        try expect(!deck.reorder(&buttons, from: 1, to: 1), "Accepted a drop on the source slot")
        try expect(!deck.reorder(&buttons, from: 1, to: 6), "Accepted a drop outside the page")
        try expect(deck.reorder(&buttons, from: 1, to: 5), "Failed to move to an empty slot")
        try expect(buttons[1].json.isEmpty && buttons[5] == app, "Move lost button data")

        buttons[1].changeAction(to: "obs_scene")
        buttons[1]["scene"] = "Live"
        let scene = buttons[1]
        try expect(deck.reorder(&buttons, from: 5, to: 1), "Failed to swap occupied slots")
        try expect(buttons[1] == app && buttons[5] == scene, "Swap lost button data")
        for index in [0, 2, 3, 4] {
            try expect(buttons[index] == deck.pages[0][index], "Reorder changed an unrelated slot")
        }
        try deck.validate(buttons, replacing: 0)
    }

    private static func testKeyboardReordering() throws {
        let deck = try RemoteDeck(data: fixture)
        var buttons = deck.pages[0]
        buttons[1].changeAction(to: "obs_scene")
        buttons[1]["scene"] = "Live"
        let original = buttons
        var slot = 1
        var keyboard = DeckGridKeyboard()

        _ = keyboard.handle(.toggle, slot: &slot, buttons: &buttons, deck: deck)
        try expect(keyboard.source == 1, "Space did not pick up the selected button")
        _ = keyboard.handle(.move(column: 1, row: 0), slot: &slot, buttons: &buttons, deck: deck)
        _ = keyboard.handle(.move(column: 1, row: 0), slot: &slot, buttons: &buttons, deck: deck)
        try expect(slot == 2, "Right arrow crossed the row boundary")
        _ = keyboard.handle(.toggle, slot: &slot, buttons: &buttons, deck: deck)
        try expect(keyboard.source == 1 && buttons == original, "Space dropped on a protected slot")

        _ = keyboard.handle(.move(column: 0, row: 1), slot: &slot, buttons: &buttons, deck: deck)
        _ = keyboard.handle(.toggle, slot: &slot, buttons: &buttons, deck: deck)
        try expect(slot == 5 && keyboard.source == nil && buttons[5] == original[1] && buttons[1].json.isEmpty,
                   "Space did not move the button into the empty destination")
        for index in [0, 2, 3, 4] {
            try expect(buttons[index] == original[index], "Keyboard move changed an unrelated slot")
        }

        let moved = buttons
        _ = keyboard.handle(.toggle, slot: &slot, buttons: &buttons, deck: deck)
        _ = keyboard.handle(.move(column: 0, row: -1), slot: &slot, buttons: &buttons, deck: deck)
        _ = keyboard.handle(.cancel, slot: &slot, buttons: &buttons, deck: deck)
        try expect(keyboard.source == nil && buttons == moved, "Escape did not cancel without changes")
        _ = keyboard.handle(.toggle, slot: &slot, buttons: &buttons, deck: deck)
        try expect(keyboard.source == nil, "Space picked up a protected button")
    }

    private static func testPageArchive() throws {
        let deck = try RemoteDeck(data: fixture)
        let original = deck.pages[0]
        var source = original
        source[1].changeAction(to: "obs_scene")
        source[1]["scene"] = "Preview"
        var destination = original
        destination[5].changeAction(to: "obs_scene")
        destination[5]["scene"] = "Old scene"

        let data = try DeckPageArchive.exportButtons(source, deck: deck)
        let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let payload = object["buttons"] as! [Any]
        for index in [0, 2, 3, 4] {
            try expect(payload[index] is NSNull, "Export included a locked slot")
        }
        let imported = try DeckPageArchive.importButtons(from: data, into: destination, deck: deck)
        try expect(imported == source, "Import did not preserve locked slots or apply editable slots")
        try deck.validate(imported, replacing: 0)

        var changed = object
        changed["cols"] = 4
        do {
            _ = try DeckPageArchive.importButtons(from: JSONSerialization.data(withJSONObject: changed),
                                                  into: destination, deck: deck)
            throw TestFailure(message: "Imported a page with incompatible dimensions")
        } catch DeckPageArchive.ArchiveError.gridSize {}
        changed = object
        var modified = payload
        modified[1] = ["action": "pc_run", "value": "test"]
        changed["buttons"] = modified
        do {
            _ = try DeckPageArchive.importButtons(from: JSONSerialization.data(withJSONObject: changed),
                                                  into: destination, deck: deck)
            throw TestFailure(message: "Imported a protected button")
        } catch DeckPageArchive.ArchiveError.unsupportedButton(1) {}
        try expect(DeckPageArchive.filename(device: "Echo Show.local", pageNumber: 3) ==
                   "Echo-Show.local-deck-page-03.json", "Unexpected page export filename")
    }

    private static func testSave(_ remote: DeckRemote) async throws {
        let original = try RemoteDeck(data: fixture)
        try expect(original.pages[0].count == 6 && original.pages[0][5].json.isEmpty, "Page padding")

        var buttons = original.pages[0]
        buttons[1].changeAction(to: "pc_open")
        buttons[1]["computer"] = "Studio"
        buttons[1]["value"] = "com.apple.Safari"
        do {
            try original.validate(buttons, replacing: 0)
            throw TestFailure(message: "Accepted a bundle identifier")
        } catch DeckRemoteError.invalidButton(1, _) {}
        buttons[1]["value"] = "QuickTime Player"

        var modified = buttons
        modified.swapAt(0, 5)
        do {
            try original.validate(modified, replacing: 0)
            throw TestFailure(message: "Moved a protected button")
        } catch DeckRemoteError.protectedButton {}
        modified = buttons
        modified[2]["label"] = "Changed"
        do {
            try original.validate(modified, replacing: 0)
            throw TestFailure(message: "Edited a protected button")
        } catch DeckRemoteError.protectedButton {}

        DeckFixtureProtocol.respond { request in
            try expect(request.value(forHTTPHeaderField: "X-Techo5-Remote") != nil, "Missing signature")
            switch request.httpMethod {
            case "GET":
                try expect(request.url?.path == "/api/v1/deck", "Wrong load path")
                return (200, fixture)
            case "PUT":
                try expect(request.url?.path == "/api/v1/deck/pages/0", "Wrong save path")
                let body = try requestBody(request)
                let json = try JSONSerialization.jsonObject(with: body) as? [[String: Any]]
                try expect(json?.map(DeckButton.init(json:)) == buttons, "Payload changed button data or positions")
                var root = try JSONSerialization.jsonObject(with: fixture) as! [String: Any]
                root["pages"] = [["buttons": json!]]
                return (200, try JSONSerialization.data(withJSONObject: root))
            default:
                throw TestFailure(message: "Unexpected method")
            }
        }
        let saved = try await remote.save(buttons, at: 0, from: original)
        try expect(saved.pages[0] == buttons, "Save response lost button data")

        DeckFixtureProtocol.respond { request in
            try expect(request.httpMethod == "GET", "Sent a write after a conflicting edit")
            var root = try JSONSerialization.jsonObject(with: fixture) as! [String: Any]
            root["pages"] = [["buttons": []]]
            return (200, try JSONSerialization.data(withJSONObject: root))
        }
        do {
            _ = try await remote.save(buttons, at: 0, from: original)
            throw TestFailure(message: "Accepted stale page")
        } catch DeckRemoteError.changed {}
    }

    private static func testShrunkGrid(_ remote: DeckRemote) async throws {
        var root = try JSONSerialization.jsonObject(with: fixture) as! [String: Any]
        let hidden: [String: Any] = ["action": "pc_type", "computer": "Studio"]
        let stored: [[String: Any]] = [["action": "obs_scene", "scene": "Live"], [:], [:], [:], hidden]
        root["cols"] = 2
        root["rows"] = 1
        root["computers"] = []
        root["pages"] = [["buttons": stored]]
        let originalData = try JSONSerialization.data(withJSONObject: root)
        let original = try RemoteDeck(data: originalData)
        try expect(original.pages[0].count == 2 && original.storedPages[0].count == 5,
                   "Did not distinguish visible from hidden slots")
        try expect(original.computers.isEmpty && original.hasLockedButtons(on: 0),
                   "Expected to load an unpaired Deck and account for its hidden protected button")

        var buttons = original.pages[0]
        buttons[0]["scene"] = "Preview"
        var response = stored
        response[0] = buttons[0].json
        root["pages"] = [["buttons": response]]
        let savedData = try JSONSerialization.data(withJSONObject: root)
        DeckFixtureProtocol.respond { request in
            if request.httpMethod == "GET" { return (200, originalData) }
            try expect(request.httpMethod == "PUT", "Unexpected mutation")
            let sent = try JSONSerialization.jsonObject(with: requestBody(request)) as! [[String: Any]]
            try expect(sent.count == 2, "PUT included slots outside the current grid")
            return (200, savedData)
        }
        let saved = try await remote.save(buttons, at: 0, from: original)
        try expect(saved.pages[0] == buttons && saved.storedPages[0].last?.isProtected == true,
                   "Did not preserve the hidden button in the save response")

        DeckFixtureProtocol.respond { request in
            try expect(request.httpMethod == "GET", "Sent DELETE for a page with a hidden protected slot")
            return (200, savedData)
        }
        do {
            _ = try await remote.delete(at: 0, from: saved)
            throw TestFailure(message: "Deleted a page with a hidden protected slot")
        } catch DeckRemoteError.protectedButton {}

        response[4]["label"] = "Changed remotely"
        root["pages"] = [["buttons": response]]
        let modifiedData = try JSONSerialization.data(withJSONObject: root)
        DeckFixtureProtocol.respond { request in
            try expect(request.httpMethod == "GET", "Sent PUT after a hidden slot changed")
            return (200, modifiedData)
        }
        do {
            _ = try await remote.save(buttons, at: 0, from: saved)
            throw TestFailure(message: "Accepted a stale hidden slot")
        } catch DeckRemoteError.changed {}
    }

    private static func testDelete(_ remote: DeckRemote) async throws {
        DeckFixtureProtocol.respond { request in
            try expect(request.httpMethod == "GET", "Sent DELETE for a protected page")
            return (200, fixture)
        }
        do {
            let original = try RemoteDeck(data: fixture)
            _ = try await remote.delete(at: 0, from: original)
            throw TestFailure(message: "Deleted a protected page")
        } catch DeckRemoteError.protectedButton {}

        var root = try JSONSerialization.jsonObject(with: fixture) as! [String: Any]
        root["pages"] = [["buttons": []]]
        let editable = try JSONSerialization.data(withJSONObject: root)
        root["pages"] = []
        let empty = try JSONSerialization.data(withJSONObject: root)
        DeckFixtureProtocol.respond { request in
            if request.httpMethod == "GET" { return (200, editable) }
            try expect(request.httpMethod == "DELETE" && request.url?.path == "/api/v1/deck/pages/0",
                       "Wrong delete method or path")
            return (200, empty)
        }
        let original = try RemoteDeck(data: editable)
        let deleted = try await remote.delete(at: 0, from: original)
        try expect(deleted.pages.isEmpty, "Did not use the delete response")

        DeckFixtureProtocol.respond { request in
            if request.httpMethod == "GET" { return (200, empty) }
            try expect(request.httpMethod == "PUT" && request.url?.path == "/api/v1/deck/pages/0",
                       "Wrong add method or path")
            return (200, editable)
        }
        let added = try await remote.save(deleted.emptyPage, at: 0, from: deleted)
        try expect(added.pages.count == 1, "Did not use the add response")
    }

    private static func testServerError(_ remote: DeckRemote) async throws {
        DeckFixtureProtocol.respond { _ in (400, Data("{\"error\":\"Deck is unavailable\"}".utf8)) }
        do {
            _ = try await remote.load()
            throw TestFailure(message: "Accepted an HTTP error")
        } catch DeckRemoteError.server(400, "Deck is unavailable") {}
    }

    private static func requestBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { throw TestFailure(message: "Missing body") }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { return result }
            guard count > 0 else { throw TestFailure(message: "Could not read body") }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
}

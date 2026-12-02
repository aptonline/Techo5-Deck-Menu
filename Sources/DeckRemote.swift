import CryptoKit
import Foundation
import Security

enum DeckRemoteError: LocalizedError {
    case address, random, changed, protectedButton
    case response(String)
    case invalidButton(Int, String)
    case server(Int, String?)

    var errorDescription: String? {
        switch self {
        case .address: return "Enter the Echo Show’s host name or IP address, with an optional port."
        case .random: return "Could not generate a request nonce."
        case .response(let reason): return "The device returned an invalid Deck response. \(reason)"
        case .changed: return "The Deck changed on the device. Revert your draft and reload before editing again."
        case .protectedButton: return "This page contains buttons that must be edited on the Echo Show setup page."
        case let .invalidButton(slot, reason): return "Button \(slot + 1): \(reason)"
        case let .server(status, detail):
            if let detail, !detail.isEmpty { return "The Echo Show returned HTTP \(status): \(detail)" }
            if status == 401 || status == 403 {
                return "The Echo Show refused access (HTTP \(status)). Check the Remote API switch, key, and device clock."
            }
            return "The Echo Show returned HTTP \(status)."
        }
    }
}

struct DeckButton: Equatable {
    // Preserve every field returned by GET, including fields the editor does not know.
    private(set) var json: [String: Any] = [:]
    static let protectedActions: Set<String> = ["pc_keys", "pc_type", "pc_run"]

    var action: String { self["action"] }
    var isProtected: Bool { Self.protectedActions.contains(action) }

    subscript(field: String) -> String {
        get { json[field] as? String ?? "" }
        set { json[field] = newValue.isEmpty ? nil : newValue }
    }

    mutating func changeAction(to action: String) {
        let appearance = json.filter { ["label", "icon", "color"].contains($0.key) }
        json = action.isEmpty ? [:] : appearance
        self["action"] = action
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        NSDictionary(dictionary: lhs.json).isEqual(to: rhs.json)
    }
}

struct RemoteDeck {
    struct Computer: Decodable {
        let name: String
        let connected: Bool
        let apps: [String]
    }

    struct Action: Decodable, Identifiable {
        let id: String
        let label: String
        let api: Bool

        var isEditable: Bool {
            api && (id.isEmpty || id == "pc_open" || id.hasPrefix("obs_"))
        }

        static func requiredFields(for action: String) -> [String] {
            switch action {
            case "obs_scene": return ["scene"]
            case "obs_source": return ["scene", "source"]
            case "obs_mute": return ["input"]
            default: return []
            }
        }
    }

    private struct Metadata: Decodable {
        struct Limits: Decodable {
            let pages_max: Int
            let text_max: Int
            let value_max: Int
        }

        let cols: Int
        let rows: Int
        let computers: [Computer]
        let actions: [Action]
        let colors: [String]
        let limits: Limits
    }

    private let metadata: Metadata
    let pages: [[DeckButton]]
    let storedPages: [[DeckButton]]
    var cols: Int { metadata.cols }
    var rows: Int { metadata.rows }
    var computers: [Computer] { metadata.computers }
    var actions: [Action] { metadata.actions }
    var colors: [String] { metadata.colors }
    var maxPages: Int { metadata.limits.pages_max }
    var emptyPage: [DeckButton] { Array(repeating: DeckButton(), count: cols * rows) }

    init(data: Data) throws {
        let metadata: Metadata
        do {
            metadata = try JSONDecoder().decode(Metadata.self, from: data)
        } catch DecodingError.keyNotFound(let key, _) {
            throw DeckRemoteError.response("Missing field \(key.stringValue).")
        } catch DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context) {
            let field = context.codingPath.map(\.stringValue).joined(separator: ".")
            let reason = field.isEmpty ? "Expected a Deck JSON object." : "Unexpected value for \(field)."
            throw DeckRemoteError.response(reason)
        } catch {
            throw DeckRemoteError.response("Expected a Deck JSON object. Check the Echo Show address and port.")
        }
        guard (2...6).contains(metadata.cols), (1...4).contains(metadata.rows),
              (1...10).contains(metadata.limits.pages_max),
              metadata.limits.text_max > 0, metadata.limits.value_max > 0 else {
            throw DeckRemoteError.response("The reported grid size or button limits are unsupported.")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawPages = root["pages"] as? [[String: Any]],
              rawPages.count <= metadata.limits.pages_max else {
            throw DeckRemoteError.response("Expected a list of Deck pages within the reported limit.")
        }
        let slots = metadata.cols * metadata.rows
        self.metadata = metadata
        storedPages = try rawPages.enumerated().map { index, page in
            guard let buttons = page["buttons"] as? [[String: Any]],
                  buttons.allSatisfy({ $0["action"] == nil || $0["action"] is String }) else {
                throw DeckRemoteError.response("Page \(index + 1) contains an invalid button list.")
            }
            return buttons.map(DeckButton.init(json:)) +
                Array(repeating: DeckButton(), count: max(0, slots - buttons.count))
        }
        // Firmware keeps buttons from a previously larger grid. PUT accepts only the visible
        // slots and the device maintains the trailing buttons, so keep the full rows for checks.
        pages = storedPages.map { Array($0.prefix(slots)) }
    }

    func hasLockedButtons(on index: Int) -> Bool {
        storedPages[index].contains { !canEdit($0) }
    }

    func apps(on computer: String) -> [String] {
        computers.first { $0.name == computer }?.apps ?? []
    }

    func canEdit(_ button: DeckButton) -> Bool {
        button.action.isEmpty || actions.contains { $0.id == button.action && $0.isEditable }
    }

    /// Moving onto an occupied slot swaps the two buttons without shifting any other slot.
    func reorder(_ buttons: inout [DeckButton], from source: Int, to destination: Int) -> Bool {
        guard source != destination, buttons.indices.contains(source), buttons.indices.contains(destination),
              !buttons[source].action.isEmpty, canEdit(buttons[source]), canEdit(buttons[destination]) else {
            return false
        }
        buttons.swapAt(source, destination)
        return true
    }

    func validate(_ buttons: [DeckButton], replacing index: Int) throws {
        guard (0...pages.count).contains(index), index < maxPages,
              buttons.count == emptyPage.count else { throw DeckRemoteError.changed }
        let original = index == pages.count ? emptyPage : pages[index]
        for (slot, button) in buttons.enumerated() where button != original[slot] {
            guard !original[slot].isProtected, !button.isProtected,
                  canEdit(original[slot]), canEdit(button) else {
                throw DeckRemoteError.protectedButton
            }
            if button.action == "pc_open", !apps(on: button["computer"]).contains(button["value"]) {
                throw DeckRemoteError.invalidButton(slot, "Choose an app reported by the paired computer.")
            }
            for field in Action.requiredFields(for: button.action)
                where button[field].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw DeckRemoteError.invalidButton(slot, "Enter a value for \(field).")
            }
            for (field, value) in button.json where value is String {
                let limit = field == "value" ? metadata.limits.value_max : metadata.limits.text_max
                if button[field].utf8.count > limit {
                    throw DeckRemoteError.invalidButton(slot, "\(field.capitalized) exceeds the device’s limit of \(limit) bytes.")
                }
            }
        }
    }
}

enum DeckPageArchive {
    enum ArchiveError: LocalizedError {
        case format, gridSize, tooLarge, unsupportedButton(Int)

        var errorDescription: String? {
            switch self {
            case .format: return "Choose a valid Deck Editor page JSON file."
            case .gridSize: return "The file’s grid size must match the connected Deck."
            case .tooLarge: return "The page file exceeds 1 MB."
            case .unsupportedButton(let slot): return "The file contains an unsupported action in slot \(slot + 1)."
            }
        }
    }

    static func filename(device: String, pageNumber: Int) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let device = device.components(separatedBy: allowed.inverted)
            .filter { !$0.isEmpty }.joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        let stem = device.isEmpty ? "echo-show" : String(device.prefix(100))
        return String(format: "%@-deck-page-%02d.json", stem, pageNumber)
    }

    static func exportButtons(_ buttons: [DeckButton], deck: RemoteDeck) throws -> Data {
        guard buttons.count == deck.emptyPage.count else { throw ArchiveError.gridSize }
        let entries: [Any] = buttons.map { button in
            if deck.canEdit(button) { return button.json }
            return NSNull()
        }
        return try JSONSerialization.data(
            withJSONObject: ["version": 1, "cols": deck.cols, "rows": deck.rows, "buttons": entries],
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    static func importButtons(from data: Data, into current: [DeckButton], deck: RemoteDeck) throws -> [DeckButton] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              root["version"] as? Int == 1, let cols = root["cols"] as? Int, let rows = root["rows"] as? Int,
              let entries = root["buttons"] as? [Any] else { throw ArchiveError.format }
        guard cols == deck.cols, rows == deck.rows, entries.count == current.count,
              current.count == deck.emptyPage.count else { throw ArchiveError.gridSize }
        return try entries.enumerated().map { slot, entry in
            if entry is NSNull { return current[slot] }
            guard let json = entry as? [String: Any], json["action"] == nil || json["action"] is String else {
                throw ArchiveError.format
            }
            let imported = DeckButton(json: json)
            guard deck.canEdit(imported) else { throw ArchiveError.unsupportedButton(slot) }
            return deck.canEdit(current[slot]) ? imported : current[slot]
        }
    }
}

struct DeckGridKeyboard {
    enum Command {
        case move(column: Int, row: Int)
        case toggle
        case cancel
    }

    private(set) var source: Int?

    mutating func cancel() { source = nil }

    mutating func handle(_ command: Command, slot: inout Int,
                         buttons: inout [DeckButton], deck: RemoteDeck) -> Bool {
        guard buttons.indices.contains(slot) else { return false }
        switch command {
        case let .move(column, row):
            let nextColumn = slot % deck.cols + column
            let nextSlot = (slot / deck.cols + row) * deck.cols + nextColumn
            if (0..<deck.cols).contains(nextColumn), buttons.indices.contains(nextSlot) {
                slot = nextSlot
            }
        case .toggle:
            if let source {
                if source == slot || deck.reorder(&buttons, from: source, to: slot) { cancel() }
            } else if !buttons[slot].action.isEmpty && deck.canEdit(buttons[slot]) {
                source = slot
            }
        case .cancel:
            guard source != nil else { return false }
            cancel()
        }
        return true
    }
}

struct DeckRemote {
    private static let deckPath = "/api/v1/deck"
    let origin: URL
    private let secret: SymmetricKey
    private let session: URLSession

    init(address: String, key: String, session: URLSession? = nil) throws {
        origin = try Self.parseOrigin(address)
        secret = SymmetricKey(data: HMAC<SHA256>.authenticationCode(
            for: Data(key.utf8), using: SymmetricKey(data: Data("techo5-remote v1".utf8))
        ))
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        self.session = session ?? URLSession(configuration: config)
    }

    static func setupURL(for address: String) throws -> URL {
        try parseOrigin(address).appending(path: "setup")
    }

    private static func parseOrigin(_ address: String) throws -> URL {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = address.contains("://") ? address : "http://\(address)"
        guard var parts = URLComponents(string: input),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              (1...65535).contains(parts.port ?? 8181) else { throw DeckRemoteError.address }
        parts.path = ""
        parts.port = parts.port ?? 8181
        guard let origin = parts.url else { throw DeckRemoteError.address }
        return origin
    }

    func load() async throws -> RemoteDeck {
        try await send("GET", path: Self.deckPath)
    }

    func save(_ buttons: [DeckButton], at index: Int, from original: RemoteDeck) async throws -> RemoteDeck {
        let current = try await checkCurrent(original, through: index)
        try current.validate(buttons, replacing: index)
        let body = try JSONSerialization.data(withJSONObject: buttons.map(\.json), options: [.sortedKeys])
        return try await send("PUT", path: "\(Self.deckPath)/pages/\(index)", body: body)
    }

    func delete(at index: Int, from original: RemoteDeck) async throws -> RemoteDeck {
        let current = try await checkCurrent(original, through: original.pages.count)
        guard current.pages.indices.contains(index) else { throw DeckRemoteError.changed }
        guard !current.hasLockedButtons(on: index) else {
            throw DeckRemoteError.protectedButton
        }
        return try await send("DELETE", path: "\(Self.deckPath)/pages/\(index)")
    }

    // The API has no conditional write. Re-read before mutating to catch edits
    // and page index shifts made since this editor loaded the draft.
    private func checkCurrent(_ original: RemoteDeck, through index: Int) async throws -> RemoteDeck {
        let current = try await load()
        guard current.cols == original.cols, current.rows == original.rows,
              current.pages.count == original.pages.count,
              current.storedPages.prefix(index + 1) == original.storedPages.prefix(index + 1) else {
            throw DeckRemoteError.changed
        }
        return current
    }

    func request(_ method: String, path: String, body: Data? = nil, timestamp: Int, nonce: String) -> URLRequest {
        let url = URL(string: path, relativeTo: origin)!.absoluteURL
        let hash = Self.hex(SHA256.hash(data: body ?? Data()))
        let signed = ["v1", method, path, String(timestamp), nonce, hash, ""].joined(separator: "\n")
        let signature = Self.hex(HMAC<SHA256>.authenticationCode(for: Data(signed.utf8), using: secret))
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("v1 \(timestamp) \(nonce) \(signature)", forHTTPHeaderField: "X-Techo5-Remote")
        return request
    }

    private func send(_ method: String, path: String, body: Data? = nil) async throws -> RemoteDeck {
        var bytes = [UInt8](repeating: 0, count: 12)
        let result = bytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard result == errSecSuccess else { throw DeckRemoteError.random }
        let request = request(method, path: path, body: body,
                              timestamp: Int(Date().timeIntervalSince1970), nonce: Self.hex(bytes))
        let (data, response) = try await session.data(for: request, delegate: DeckNoRedirect())
        guard let http = response as? HTTPURLResponse else {
            throw DeckRemoteError.response("Expected an HTTP reply.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let detail = object?["error"] as? String ?? object?["message"] as? String
            let plain = http.statusCode == 400 ? String(data: data, encoding: .utf8) : nil
            throw DeckRemoteError.server(http.statusCode, (detail ?? plain).map { String($0.prefix(500)) })
        }
        return try RemoteDeck(data: data)
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

private final class DeckNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}


struct SavedDeckConnection: Codable, Equatable {
    let address: String
    let key: String

    private static var directory: URL {
        URL.applicationSupportDirectory
            .appending(path: "TECHO5 Deck", directoryHint: .isDirectory)
            .appending(path: "Deck Editor Credentials", directoryHint: .isDirectory)
    }

    static func load(in directory: URL = Self.directory) throws -> Self? {
        let file = directory.appending(path: "connection.json")
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    func save(in directory: URL = Self.directory) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let file = directory.appending(path: "connection.json")
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func forget(in directory: URL = Self.directory) throws {
        do {
            try FileManager.default.removeItem(at: directory.appending(path: "connection.json"))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    /// Keychain is accessed only when the user explicitly imports an older connection.
    static func loadFromLegacyKeychain() throws -> Self? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.techo5.deck.menubar.remote-api",
            kSecAttrAccount as String: "deck-editor",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status == errSecSuccess ? errSecDecode : status))
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

import Foundation
import ImageIO
import UIKit

/// The gateway and the public directory use the same listing format. An installed copy's
/// profile name belongs to that copy, while its catalog id stays the same across renames.
nonisolated struct MarketAgent: Identifiable, Sendable {
    let id, title, summary, category, maintainer, tier: String
    let job, limits, instructions, version, sha, requiresHermes: String?
    let portrait: URL?
    let toolsets: [String]
    let requirements, skills, starters, routines: [Line]
    let featured: Int?
    let reviewed: Bool
    let bundledSource: Bool
    let serverNote: String?
    private let keywords: String

    struct Line: Sendable {
        let title: String
        let detail: String
        var note: String? = nil
    }

    static func recalled(_ row: JSONValue) -> Bool {
        guard let flag = row["recalled"] else { return false }
        return flag != .null && flag != .bool(false) && flag != .string("")
    }

    static func writable(_ row: JSONValue) -> Bool {
        !["read_only", "readonly", "locked", "managed"].contains { row[$0]?.bool == true }
    }

    static func validID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// Keep argument boundaries visible and reject network targets with embedded credentials.
    private static func serverTarget(_ item: JSONValue) -> String? {
        let address = item["url"]?.nonEmptyString
        if let command = item["command"]?.nonEmptyString {
            guard address == nil, item["args"] == nil || item["args"]?.array != nil else { return nil }
            let arguments = item["args"]?.array ?? []
            let values = arguments.compactMap(\.string)
            guard values.count == arguments.count,
                  let data = try? JSONEncoder().encode([command] + values) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        guard let address, let url = URLComponents(string: address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return address
    }

    var page: URL { URL(string: "https://hermesagent.com/marketplace/agents/\(id)")! }
    var tierTitle: String {
        switch tier {
        case "official": hqText("Official")
        case "verified": hqText("Verified")
        case "community": hqText("Community")
        default: hqText("Unknown publisher")
        }
    }

    init?(_ json: JSONValue) {
        guard let id = json["name"]?.string, Self.validID(id),
              let title = json["title"]?.nonEmptyString else { return nil }
        self.id = id
        self.title = title
        summary = json["description"]?.nonEmptyString ?? ""
        category = json["category"]?.nonEmptyString?.replacingOccurrences(of: "-", with: " ").capitalized ?? hqText("Other")
        tier = json["tier"]?.string ?? ""
        maintainer = json["maintainer"]?.nonEmptyString ?? ""
        job = json["job"]?.nonEmptyString
        limits = json["notMyJob"]?.nonEmptyString
        instructions = json["instructions"]?.nonEmptyString
        version = json["version"]?.nonEmptyString
        sha = json["sha"]?.nonEmptyString
        requiresHermes = json["requiresHermes"]?.nonEmptyString
        featured = json["featured"]?.int
        let path = "/docs/api/agent-art/\(id).webp"
        // Gateway previews often omit avatarPath for bundled agents. Never resolve an
        // arbitrary path, repository, image field or docs link from the response.
        portrait = json["avatarPath"]?.string == path || json["bundled"]?.bool == true
            ? URL(string: MarketAgentAssets.origin + path) : nil
        toolsets = json["toolsets"]?.array?.compactMap(\.nonEmptyString) ?? []
        func rows(_ key: String) -> [JSONValue] { json[key]?.array ?? [] }
        let bundled = json["bundled"]?.bool == true
        bundledSource = bundled && json["version"]?.string == version &&
            ["sha", "repo", "subdir"].allSatisfy {
                json[$0] == nil || json[$0] == .null || json[$0]?.string == ""
            }
        let pinned = sha?.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
        let servers = rows("mcpServers")
        let complete = (json["mcpServers"] == nil || json["mcpServers"]?.array != nil)
            && servers.allSatisfy { $0["name"]?.nonEmptyString != nil && Self.serverTarget($0) != nil }
        reviewed = complete && !toolsets.isEmpty && version != nil && (sha == nil ? bundled : pinned)
            && !Self.recalled(json) && json["published"]?.bool != false && Self.writable(json)
        serverNote = servers.isEmpty ? nil : hqText(bundled && tier == "official"
            ? "MCP servers for this bundled official agent start enabled." : "MCP servers start switched off.")
        requirements = [("connectors", "App"), ("plugins", "Plugin"), ("mcpServers", "MCP server"), ("envRequires", "Key")]
            .flatMap { key, kind in
                rows(key).compactMap { item -> Line? in
                    guard let name = item["name"]?.nonEmptyString ?? item["slug"]?.nonEmptyString else { return nil }
                    let required = item["required"]?.bool ?? (key == "envRequires")
                    var notes = [item["description"]?.nonEmptyString].compactMap { $0 }
                    if key == "mcpServers" {
                        if let target = Self.serverTarget(item) { notes.append(target) }
                        // Disclose variable and header names only. Never store their values.
                        for field in ["env", "headers"] {
                            if let names = item[field]?.object?.keys.sorted(), !names.isEmpty {
                                notes.append(names.joined(separator: ", "))
                            }
                        }
                    }
                    return Line(title: name, detail: hqText(kind) + " · " + hqText(required ? "Required" : "Optional"),
                                note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
                }
            }
        skills = (rows("skills") + rows("playbooks")).compactMap {
            guard let name = $0["title"]?.nonEmptyString ?? $0["name"]?.nonEmptyString else { return nil }
            return Line(title: name, detail: $0["description"]?.nonEmptyString ?? "")
        }
        starters = rows("starters").compactMap {
            guard let label = $0["label"]?.nonEmptyString, let prompt = $0["prompt"]?.nonEmptyString else { return nil }
            return Line(title: label, detail: prompt)
        }
        routines = rows("routines").compactMap {
            guard let name = $0["name"]?.nonEmptyString else { return nil }
            let timing = [$0["schedule"]?.nonEmptyString, $0["deliver"]?.nonEmptyString].compactMap { $0 }
            return Line(title: name, detail: timing.joined(separator: " · "), note: $0["description"]?.nonEmptyString)
        }
        let words = [id, title, summary, category, hqText(category), maintainer, tier, job ?? ""] + toolsets + rows("tags").compactMap(\.nonEmptyString)
        keywords = (words + requirements.map(\.title) + skills.map(\.title)).joined(separator: " ")
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { keywords.localizedStandardContains(String($0)) }
    }

    func request(name: String) -> JSONValue {
        // Only release guards and the new name may cross this boundary. Ignore model_key
        // and never forward an entire catalog entry, source URL or credentials.
        var body: [String: JSONValue] = ["id": .string(id), "name": .string(name)]
        if let version { body["expected_version"] = .string(version) }
        if let sha { body["expected_sha"] = .string(sha) }
        return .object(body)
    }
}

nonisolated struct MarketAgentCopy: Identifiable, Sendable {
    let catalogID, name: String
    var displayName: String?
    var version: String?
    var recall: String?
    var id: String { name }

    static func read(_ json: JSONValue) -> Self? {
        guard let id = json["id"]?.string, MarketAgent.validID(id),
              let name = json["name"]?.string, ProfileName.isValid(name) else { return nil }
        return Self(catalogID: id, name: name, displayName: json["display_name"]?.nonEmptyString,
                    version: json["version"]?.nonEmptyString, recall: MarketAgent.recalled(json)
                        ? json["recalled"]?.nonEmptyString ?? hqText("Removed from the catalog") : nil)
    }
}

nonisolated struct MarketAgentCatalog: Sendable {
    static let route = "/api/profiles/catalog"
    let entries: [MarketAgent]
    var copies: [MarketAgentCopy]
    let publicOnly: Bool
    let recalledIDs: Set<String>
    let writable: Bool

    init(entries: [JSONValue], installed: [JSONValue], publicOnly: Bool, writable: Bool = true) throws {
        self.writable = writable
        recalledIDs = Set(installed.filter(MarketAgent.recalled).compactMap { $0["id"]?.string })
        var seen = Set<String>()
        self.entries = entries.compactMap(MarketAgent.init).filter { seen.insert($0.id).inserted }
        guard entries.isEmpty || !self.entries.isEmpty else { throw ProfilesFailure.unreadable }
        seen.removeAll()
        copies = installed.compactMap(MarketAgentCopy.read).filter { seen.insert($0.id).inserted }
        self.publicOnly = publicOnly
    }

    @concurrent static func load(_ client: any GatewayClient,
                                 feed: @Sendable () async throws -> JSONValue = MarketAgentAssets.feed) async throws -> Self {
        var installed: [JSONValue] = []
        var writable = true
        do {
            let json = try await PagesREST.json(client, "GET", route)
            guard json["error"] == nil, json["ok"]?.bool != false, let receipts = json["installed"]?.array
            else { throw ProfilesFailure.unreadable }
            writable = MarketAgent.writable(json)
            installed = receipts
            if let entries = json["entries"]?.array {
                return try Self(entries: entries, installed: installed, publicOnly: false, writable: writable)
            }
            // Older builds only know their installed copies.
            guard json["entries"] == nil else { throw ProfilesFailure.unreadable }
        } catch let error as HTTPError where [404, 405, 501].contains(error.status) {
            // No catalog on this gateway. Authentication and transport errors must surface.
        }
        try Task.checkCancellation()
        guard let published = try await feed().array else { throw ProfilesFailure.unreadable }
        return try Self(entries: published, installed: installed, publicOnly: true, writable: writable)
    }

    @concurrent static func add(_ entry: MarketAgent, name: String, via client: any GatewayClient) async throws -> [String] {
        guard entry.reviewed, ProfileName.isValid(name), name != "default" else { throw ProfilesFailure.unreadable }
        let body = try entry.request(name: name).encoded()
        let data: Data
        // Profile creation can exceed the ordinary two-minute REST ceiling. Use the same
        // authenticated gateway transport with the five-minute profile creation budget.
        if let transfers = client as? any GatewayTransfers {
            data = try await transfers.transfer("POST", route, query: [], body: body, contentType: "application/json", timeout: 300)
        } else {
            data = try await client.rest("POST", route, query: [], body: body, timeout: 300)
        }
        let result = try JSONValue.parse(data)
        guard result["name"]?.string == name, result["error"] == nil, result["ok"]?.bool != false else {
            throw ProfilesFailure.unreadable
        }
        return result["warnings"]?.array?.compactMap(\.nonEmptyString) ?? []
    }
}

/// Public metadata and WebP artwork use a separate, credential-free session. A redirect
/// must never turn a trusted catalog URL into a request to a third-party host.
nonisolated final class MarketAgentAssets: NSObject, URLSessionTaskDelegate, Sendable {
    static let origin = "https://nousresearch.github.io/hermes-agent"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.urlCache = URLCache(memoryCapacity: 12 << 20, diskCapacity: 0)
        return URLSession(configuration: config, delegate: MarketAgentAssets(), delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func read(_ url: URL, limit: Int) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= limit else { throw URLError(.badServerResponse) }
        return data
    }

    static func instructions(_ url: URL, limit: Int) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= Int64(limit)
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    static func feed() async throws -> JSONValue {
        let url = URL(string: origin + "/docs/api/agents.json")!
        return try await JSONValue.parse(read(url, limit: 8 << 20))
    }
}

extension MarketAgent {
    @concurrent func artwork() async -> UIImage? {
        guard let portrait, let data = try? await MarketAgentAssets.read(portrait, limit: 3 << 20),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 768,
                                        kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

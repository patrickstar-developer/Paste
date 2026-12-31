import Foundation

enum MCPTool: String, CaseIterable, Codable, Sendable {
    case status = "paste_status", boards = "paste_list_pinboards", search = "paste_search"
    case list = "paste_list_entries", get = "paste_get_entry"
}

struct MCPCall: Codable, Equatable, Sendable {
    let tool: MCPTool
    var scope: String?
    var query: String?
    var kind: String?
    var start: Date?
    var end: Date?
    var limit = 10
    var cursor: UUID?
    var id: UUID?
}

struct MCPResult: Codable, Sendable {
    struct Board: Codable, Sendable { let id, name: String }
    struct Item: Codable, Sendable {
        let id: UUID
        let kind, preview: String
        let truncated: Bool
    }
    var error: String?
    var enabled: Bool?
    var authorized: Bool?
    var scope: String?
    var boards: [Board]?
    var entries: [Item]?
    var nextCursor: UUID?
    var text: String?
    var count: Int { boards?.count ?? entries?.count ?? (text == nil ? 0 : 1) }
    static let denied = Self(error: "access_denied")
}

struct MCPSource: Sendable {
    let history: HistorySnapshot
    let excluded: Set<String>
}

enum MCPPrivacy {
    // Reject the whole item, including secrets beyond the preview. Never run caller-supplied regex.
    private static let sensitive = try! NSRegularExpression(pattern: [
        #"password|passwd|passphrase|pwd\b|secret|credential|token|bearer|authorization|cookie|api[ _-]?key|access[ _-]?key|private[ _-]?key|mnemonic|seed[ _-]?(phrase|words)|bip[ -]?39|otp\b|pin[ :=]|auth[ _-]?key|passcode|recovery[ _-]?(key|phrase)|ssh-|-----begin|验证码|助记词|私钥|密码|口令|密钥|パスワード|비밀번호|كلمة المرور"#,
        #"sk[-_]|gh[pousr]_|github_pat_|xox[baprs]-|AKIA[A-Z0-9]{12}|eyJ[a-z0-9_-]+\.|[a-z0-9+_=-]{24}|[0-9]{6,}|[a-z]+\d+[a-z]*[!@$%^&*]"#,
        #"(?:^|[\s"'=:,;(\x60<>|])(?:~?/(?!/)|[a-z]:\\)|file:|\\\\|/(users|etc|tmp|private|home|var|volumes|library|root|opt)/|%2f|%5c"#,
        #"https?://[^\s]*[?@#]|(?:^|\s)-[pu]\s*\S+|[a-z_]{1,64}\s*=\s*\S+|@|(?<!:)//|(?:^|\s)\.\./"#,
        #"(?:^|\s)(?=\S{8,}(?:\s|$))(?=\S*[a-z])(?=\S*\d)(?=\S*[!@#$%^&*])\S+|(?:\d[ -]?){12,19}"#,
        #"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\p{Cf}]|[\p{L}]{1,12}(?:[\s,，;]+[\p{L}]{1,12}){11}\b"#
    ].joined(separator: "|"), options: [.caseInsensitive, .anchorsMatchLines])

    static func safe(_ text: String, maxBytes: Int = 8192) -> Bool {
        guard !text.isEmpty, text.utf8.count <= maxBytes else { return false }
        let folded = text.precomposedStringWithCompatibilityMapping
        if folded.contains("/") {
            // Only URL paths with a host are shareable. No local or embedded path arguments.
            guard ClipboardEntry.textKind(folded) == .link, let url = URLComponents(string: folded),
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        }
        return sensitive.firstMatch(in: folded, range: NSRange(folded.startIndex..., in: folded)) == nil
    }
}

/// One instance per approved connection. Only handles issued here can be dereferenced.
/// Pagination remembers the visible prefix, never a global archive revision or hidden hit count.
struct MCPAccess: Sendable {
    private struct Handle: Hashable, Sendable {
        let id: UUID
        let text: String
    }
    private struct Page: Sendable {
        let token: UUID
        let call: MCPCall
        let prefix: [UUID]
    }
    let scope: String
    private var handles: [Handle: UUID] = [:]
    private var pages: [Page] = []

    init(scope: String) { self.scope = scope }

    mutating func read(_ request: MCPCall, source: MCPSource) -> MCPResult {
        guard request.scope == nil || request.scope == scope, (1...20).contains(request.limit) else { return .denied }
        let board = source.history.pinboards.first { $0.id.uuidString == scope && $0.rule == nil }
        guard scope == "favorites" || (board.map { MCPPrivacy.safe($0.name, maxBytes: 128) } == true) else { return .denied }
        if request.tool == .boards {
            return MCPResult(boards: board.map { [.init(id: scope, name: $0.name)] } ?? [])
        }
        var base = request
        base.cursor = nil
        var prefix: [UUID] = []
        if let token = request.cursor {
            guard let page = pages.first(where: { $0.token == token && $0.call == base }) else { return .denied }
            prefix = page.prefix
        }
        var items: [MCPResult.Item] = []
        var matched = 0
        var next: UUID?
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        for entry in source.history.entries {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return MCPResult(error: "busy") }
            guard board.map({ entry.pinboardIDs?.contains($0.id) == true }) ?? entry.isFavorite,
                  entry.kind == .text || entry.kind == .link,
                  request.kind == nil || request.kind == entry.kind.rawValue,
                  request.start.map({ entry.capturedAt >= $0 }) ?? true,
                  request.end.map({ entry.capturedAt < $0 }) ?? true,
                  !source.excluded.contains(entry.source.bundleID ?? ""),
                  MCPPrivacy.safe(entry.text) else { continue }
            let key = Handle(id: entry.id, text: entry.text)
            if request.tool == .get {
                if let id = request.id, handles[key] == id { return MCPResult(text: entry.text) }
                continue
            }
            let preview = String(entry.text.unicodeScalars.prefix(80))
            if let query = request.query, !HistorySearch.matchesVisibleText(preview, query: query) { continue }
            if matched < prefix.count {
                guard handles[key] == prefix[matched] else { return .denied }
                matched += 1
                continue
            }
            if items.count == request.limit {
                if handles.count < 512 {
                    let token = UUID()
                    pages.append(Page(token: token, call: base, prefix: prefix + items.map(\.id)))
                    if pages.count > 32 { pages.removeFirst() }
                    next = token
                }
                break
            }
            guard handles.count < 512 || handles[key] != nil else { return MCPResult(error: "session_limit") }
            let id = handles[key] ?? UUID()
            handles[key] = id
            items.append(.init(id: id, kind: entry.kind.rawValue, preview: preview, truncated: preview != entry.text))
        }
        guard request.tool != .get, matched == prefix.count else { return .denied }
        return MCPResult(scope: scope, entries: items, nextCursor: next)
    }
}

import AppKit
import Combine

@MainActor
final class MCPController: ObservableObject {
    struct Event: Identifiable {
        let id = UUID()
        let time = Date()
        let client, action, decision: String
        let count: Int
    }

    @MainActor
    final class Session: Identifiable {
        nonisolated let id = UUID()
        let credential = UUID()
        let channel: MCPChannel
        let label: String
        var access: MCPAccess?
        var deadline = ContinuousClock.now.advanced(by: .seconds(90))
        var expires: Date?
        var prompt: String?
        var decision: Bool?
        var calls: [ContinuousClock.Instant] = []
        var worker: Task<(MCPAccess, MCPResult), Never>?

        init(_ channel: MCPChannel, pid: pid_t) {
            self.channel = channel
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            let parent = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info.pbi_ppid : 0
            var name = [CChar](repeating: 0, count: 64)
            let n = parent > 0 ? proc_name(Int32(parent), &name, UInt32(name.count)) : 0
            let executable = String(decoding: name.prefix(max(0, Int(n))).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
            label = "\(executable.isEmpty ? "Host" : executable) (\(parent)) · #\(pid)"
        }
    }

    @Published private(set) var enabled = false
    @Published private(set) var paused = false
    @Published private(set) var failed = false
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var events: [Event] = []
    var onRequest: (() -> Void)?
    private weak var state: AppState?
    private var listener: DispatchSourceRead?
    private var observers: Set<AnyCancellable> = []
    private var pending = 0
    private var arrivals: [ContinuousClock.Instant] = []
    private var generation = UUID()
    private let endpoint: MCPEndpoint

    init(state: AppState, endpoint: MCPEndpoint = MCPEndpoint()) {
        self.state = state
        self.endpoint = endpoint
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification] {
            workspace.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in self?.pause() }
            }.store(in: &observers)
        }
        DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))
            .sink { [weak self] _ in Task { @MainActor in self?.pause() } }.store(in: &observers)
    }

    #if MCP_FIXTURE
    var simulateLock = false
    var simulateLoadFailure = false
    #endif
    private var blocked: String? {
        #if MCP_FIXTURE
        if simulateLock { return "locked" }
        if simulateLoadFailure { return "history_unavailable" }
        #endif
        guard enabled else { return "disabled" }
        guard let state, state.isReady else { return "history_unavailable" }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return "locked" }
        if state.isPaused || paused { return "paused" }
        return nil
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        failed = false
        paused = false
        generation = UUID()
        if value {
            let active = generation
            listener = endpoint.listenForClients { [weak self] channel in self?.accept(channel, active: active) }
            failed = listener == nil
            enabled = !failed
        } else {
            enabled = false
            listener?.cancel()
            listener = nil
            disconnectAll("disabled")
        }
    }

    func pause() {
        guard enabled else { return }
        paused = true
        disconnectAll("paused")
    }
    func resume() { paused = false }

    func disconnectAll(_ reason: String = "disconnected") {
        for session in sessions { revoke(session, reason) }
    }

    func revoke(_ session: Session, _ reason: String = "revoked") {
        guard sessions.contains(where: { $0 === session }) else { return }
        session.channel.disconnect()
        session.worker?.cancel()
        session.access = nil
        session.prompt = nil
        sessions.removeAll { $0 === session }
        record(session, "connection", reason)
    }

    func approve(_ session: Session, scope: String, minutes: Int) {
        guard blocked == nil, valid(session), session.access == nil, [5, 15, 60].contains(minutes),
              scope == "favorites" || state?.pinboards.contains(where: {
                  $0.id.uuidString == scope && $0.rule == nil && MCPPrivacy.safe($0.name, maxBytes: 128)
              }) == true else { return }
        session.access = MCPAccess(scope: scope)
        session.deadline = .now.advanced(by: .seconds(minutes * 60))
        session.expires = Date().addingTimeInterval(Double(minutes * 60))
        record(session, "connection", "allowed")
    }

    func confirm(_ session: Session, allow: Bool) {
        guard session.prompt != nil else { return }
        session.decision = allow
        session.prompt = nil
        objectWillChange.send()
    }

    private func record(_ session: Session, _ action: String, _ decision: String, _ count: Int = 0) {
        events = [.init(client: session.label, action: action, decision: decision, count: count)] + events.prefix(49)
    }

    private func valid(_ session: Session) -> Bool {
        guard sessions.contains(where: { $0 === session }) else { return false }
        guard session.deadline > .now else { revoke(session, "expired"); return false }
        return true
    }

    private func accept(_ channel: MCPChannel, active: UUID) {
        arrivals.removeAll { $0.duration(to: .now) >= .seconds(60) }
        guard enabled, generation == active, pending + sessions.count < 8, arrivals.count < 24 else { return }
        arrivals.append(.now)
        pending += 1
        Task {
            let pid = await Task.detached { channel.verifiedPeer() }.value
            pending -= 1
            guard let pid, enabled, generation == active else { return }
            let session = Session(channel, pid: pid)
            guard channel.sendFrame(session.credential) else { return }
            sessions.append(session)
            defer { revoke(session, "disconnected") }
            Task { [weak session] in
                while let session, self.valid(session) { try? await Task.sleep(for: .seconds(1)) }
            }
            // Blocking reads stay on a bounded number of GCD workers, never the main actor.
            while valid(session) {
                let packet: MCPEnvelope? = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(returning: channel.receiveFrame(MCPEnvelope.self))
                    }
                }
                guard let packet, packet.token == session.credential, valid(session) else { return }
                let first = session.calls.isEmpty
                session.calls.removeAll { $0.duration(to: .now) >= .seconds(60) }
                let call = packet.call
                let response: MCPResult
                if session.calls.count >= 60 {
                    record(session, call.tool.rawValue, "rate_limited")
                    _ = channel.sendFrame(MCPResult(error: "rate_limited"))
                    return
                } else if let blocked {
                    record(session, call.tool.rawValue, blocked)
                    _ = channel.sendFrame(MCPResult(error: blocked, enabled: true, authorized: false))
                    return
                } else {
                    session.calls.append(.now)
                    if first { onRequest?() }
                    response = await evaluate(call, session)
                }
                guard valid(session), blocked == nil else { return }
                record(session, call.tool.rawValue, response.error ?? (session.access == nil ? "pending" : "allowed"), response.count)
                guard channel.sendFrame(response) else { return }
            }
        }
    }

    private func evaluate(_ call: MCPCall, _ session: Session) async -> MCPResult {
        if call.tool == .status {
            return MCPResult(enabled: true, authorized: session.access != nil, scope: session.access?.scope)
        }
        guard let access = session.access, let state else { return .denied }
        var confirmed: String?
        for _ in 0..<3 {
            guard valid(session), blocked == nil else { return .denied }
            let source = state.mcpSource
            let worker = Task.detached(priority: .utility) {
                var copy = access
                let result = copy.read(call, source: source)
                return (copy, result)
            }
            session.worker = worker
            let (updated, result) = await worker.value
            session.worker = nil
            guard valid(session), blocked == nil else { return .denied }
            if !state.isCurrent(source) { continue }
            if let text = result.text, confirmed != text {
                session.prompt = text
                session.decision = nil
                objectWillChange.send()
                onRequest?()
                let deadline = ContinuousClock.now.advanced(by: .seconds(40))
                while session.decision == nil, ContinuousClock.now < deadline, valid(session), blocked == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                session.prompt = nil
                guard session.decision == true, valid(session), blocked == nil else { return .denied }
                confirmed = text
                if !state.isCurrent(source) { continue }
            }
            session.access = updated
            return result
        }
        return MCPResult(error: "busy")
    }
}

#if MCP_FIXTURE
import SwiftUI

/// Dedicated test build only. Cannot select a real repository, pasteboard, or IPC endpoint.
@MainActor
enum MCPFixture {
    static func run(_ id: UUID) async {
        let domain = "Paste.MCPFixture.\(id)"
        let defaults = UserDefaults(suiteName: domain)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard(name: .init(domain))
        let state = AppState(directory: directory, observesClipboard: false, defaults: defaults,
                             allowsSystemChanges: false, copyPasteboard: board)
        state.mcpEndpoint = MCPEndpoint(fixture: id)
        let service = state.mcp
        precondition(!service.enabled)
        state.copyMCPConfiguration(toml: true)
        precondition(board.string(forType: .string)?.contains("[mcp_servers.paste]") == true)
        state.copyMCPConfiguration(toml: false)
        let config = try! JSONSerialization.jsonObject(with: board.data(forType: .string)!) as! [String: Any]
        let servers = config["mcpServers"] as! [String: [String: Any]]
        precondition(servers["paste"]?["args"] as? [String] == ["--mcp-stdio"])
        precondition(servers["paste"]?["command"] as? String == Bundle.main.executablePath)
        state.start()
        await state.waitForPendingOperations()
        precondition(state.isReady)
        let source = CaptureSource(name: "Fixture", bundleID: "test.fixture")
        let docs = Pinboard(name: "Docs")
        state.savePinboard(docs)
        let command = "git status --short"
        let url = "https://example.org/guide"
        for text in [command, url, "password=hunter2", "hidden fixture"] {
            state.receive(.init(content: .text(text), source: source))
        }
        await state.waitForPendingOperations()
        for entry in state.entries {
            if entry.text == url { state.pin(entry, to: docs) }
            else if entry.text != "hidden fixture" { state.toggleFavorite(entry) }
        }
        await state.waitForPendingOperations()
        state.selectScope()
        state.beginBrowsing()
        state.settingsSection = "mcp"
        let view = NSHostingView(rootView: SettingsView(state: state))
        view.frame.size = SettingsView.size
        view.layoutSubtreeIfNeeded()
        func output(_ text: String) { print(text); fflush(stdout) }
        output("ready")
        while let operation = await Task.detached(operation: { readLine() }).value {
            let last = service.sessions.last
            switch operation {
            case "enable": service.setEnabled(true); precondition(service.enabled)
            case "favorites", "board":
                service.approve(last!, scope: operation == "board" ? docs.id.uuidString : "favorites", minutes: 5)
                precondition(last?.access != nil)
            case "confirm", "deny", "revokePending":
                for _ in 0..<100 where last?.prompt == nil { try? await Task.sleep(for: .milliseconds(30)) }
                precondition(last?.prompt != nil)
                if operation == "revokePending" { service.revoke(last!) }
                else { service.confirm(last!, allow: operation == "confirm") }
            case "reject": service.revoke(last!, "denied")
            case "lock": service.simulateLock = true; service.pause()
            case "unlock": service.simulateLock = false; service.resume()
            case "loadFailure": service.simulateLoadFailure = true
            case "loaded": service.simulateLoadFailure = false
            case "expire": last!.deadline = .now
            case "pause": state.isPaused = true
            case "resume": state.isPaused = false
            case "suspend": service.pause()
            case "continue": service.resume()
            case "capture":
                state.endBrowsing()
                state.query = "parallel"
                state.receive(.init(content: .text("parallel capture"), source: source))
                await state.waitForPendingOperations()
                for _ in 0..<100 where state.filteredEntries.first?.text != "parallel capture" {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                precondition(state.filteredEntries.first?.text == "parallel capture")
            case "audit":
                let decisions = Set(service.events.map(\.decision))
                precondition(["revoked", "expired", "locked", "paused", "denied", "history_unavailable"].allSatisfy(decisions.contains))
            case "quit": break
            default: fatalError("Unexpected fixture command")
            }
            if operation == "quit" { break }
            view.layoutSubtreeIfNeeded()
            output("ok")
        }
        await state.stopAndFlush()
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: directory)
        try? await Task.sleep(for: .milliseconds(100))
        try? FileManager.default.removeItem(atPath: state.mcpEndpoint.directory)
        exit(0)
    }
}
#endif

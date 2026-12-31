import AppKit

@main
enum PasteApplication {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--mcp-stdio" {
            var endpoint = MCPEndpoint()
            #if MCP_FIXTURE
            guard let id = UUID(uuidString: ProcessInfo.processInfo.environment["PASTE_TEST_ID"] ?? "") else { return }
            endpoint = MCPEndpoint(fixture: id)
            #endif
            var helper = MCPStdio(endpoint: endpoint)
            helper.run()
            return
        }
        let application = NSApplication.shared
        #if MCP_FIXTURE
        guard let id = UUID(uuidString: ProcessInfo.processInfo.environment["PASTE_TEST_ID"] ?? "") else { return }
        Task { await MCPFixture.run(id) }
        application.run()
        #else
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
        withExtendedLifetime(delegate) {}
        #endif
    }
}

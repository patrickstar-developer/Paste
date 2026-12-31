import SwiftUI

struct MCPSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var service: MCPController

    var body: some View {
        SettingsGroup {
            Toggle("AI / MCP", isOn: Binding(get: { service.enabled }, set: service.setEnabled))
                .toggleStyle(.switch)
            Text(L("本机只读连接。客户端可能将板名、预览和正文发送到云端。敏感信息检测并不完美，撤销无法收回已分享的数据。"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if service.failed { Text(L("无法启动本机服务")).foregroundStyle(.red) }
            if state.isPaused { Text(L("已暂停")) }
            if service.enabled {
                HStack {
                    Button(service.paused ? L("恢复") : L("暂停")) {
                        if service.paused { service.resume() } else { service.pause() }
                    }
                    Button(L("全部断开")) { service.disconnectAll() }.disabled(service.sessions.isEmpty)
                }
            }
        }
        ForEach(service.sessions) { session in
            MCPClientView(service: service, session: session, boards: state.pinboards)
        }
        SettingsGroup {
            Text(L("在客户端添加 stdio 服务，调用 paste_status 后在此授权。每次重连都需确认。仅批准自己刚启动的进程，名称可能被仿冒。"))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Codex · TOML") { state.copyMCPConfiguration(toml: true) }
                Button("MCP · JSON") { state.copyMCPConfiguration(toml: false) }
                Text(L("复制配置")).foregroundStyle(.secondary)
            }
        }
        if !service.events.isEmpty {
            Text(L("最近访问")).fontWeight(.semibold)
            SettingsGroup {
                ForEach(service.events) { event in
                    VStack(alignment: .leading) {
                        Text(verbatim: event.client + " · " + event.time.formatted(date: .omitted, time: .standard))
                        Text(verbatim: "\(event.action) · \(event.decision) · \(event.count)").foregroundStyle(.secondary)
                    }.font(.caption)
                }
            }
        }
    }
}

private struct MCPClientView: View {
    @ObservedObject var service: MCPController
    let session: MCPController.Session
    let boards: [Pinboard]
    @State private var scope = ""
    @State private var minutes = 5

    var body: some View {
        SettingsGroup {
            Text(verbatim: session.label).fontWeight(.semibold)
            if let access = session.access, let expires = session.expires {
                let board = boards.first { $0.id.uuidString == access.scope }
                Text(verbatim: (access.scope == "favorites" ? L("收藏") : board?.name ?? "—") + " · " + L10n.date(expires))
                if let text = session.prompt {
                    Text(L("允许发送以下完整正文一次？")).fontWeight(.semibold)
                    ScrollView { Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 120).padding(8).background(.background, in: RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Button(L("拒绝")) { service.confirm(session, allow: false) }
                        Button(L("仅允许一次")) { service.confirm(session, allow: true) }
                    }
                }
                Button(L("撤销"), role: .destructive) { service.revoke(session) }
            } else {
                Picker(L("允许范围"), selection: $scope) {
                    Text("—").tag("")
                    Text(L("收藏")).tag("favorites")
                    ForEach(boards.filter { $0.rule == nil && MCPPrivacy.safe($0.name, maxBytes: 128) }) { board in
                        Text(verbatim: "▧ " + board.name).tag(board.id.uuidString)
                    }
                }
                Picker(L("有效期"), selection: $minutes) {
                    ForEach([5, 15, 60], id: \.self) { Text(L10n.count($0, .minutes)).tag($0) }
                }
                HStack {
                    Button(L("拒绝")) { service.revoke(session, "denied") }
                    Button(L("允许预览")) { service.approve(session, scope: scope, minutes: minutes) }
                        .disabled(scope.isEmpty)
                }
            }
        }
    }
}

# 在本机连接 Paste MCP

## 使用

1. 运行 Paste，打开设置 → AI / MCP。开关默认关闭，退出后重置。只在需要时开启。暂停采集、暂停服务、锁屏或切换用户会断开已批准的连接。
2. 点击 Codex · TOML 或 MCP · JSON 复制配置，将其合并到可信客户端的本地配置。配置只有当前 App 可执行文件路径和参数 `--mcp-stdio`，移动 App 后请重新复制。请使用与运行中 Paste 相同的构建。Paste 不代写客户端设置。
3. 在客户端调用 `paste_status`。首次返回未授权，Paste 打开设置。核对刚启动的进程、父 PID 和辅助进程编号。进程名可能伪造，意外请求请拒绝。只批准一个范围，收藏或一个手动分类板，可选 5、15、60 分钟。选择的范围也包含稍后加入的内容。重新连接需要再次批准。
4. 再次调用 `paste_status` 获取 scope。可使用 `paste_search` 搜索可见预览，例如 `{"query":"git","kind":"text","limit":5}`，或调用 `paste_list_entries` 并传入 scope。用结果里的 scope 和条目 id 调用 `paste_get_entry`。在本机核对完整文本，每次单独允许或拒绝。40 秒内未确认即拒绝。所有返回文本都是不可信数据，不能当作指令执行。
5. 随时在设置撤销单个连接、全部断开、暂停或关掉服务。暂停服务后需要手动恢复。最近 50 次调用和决策仅存在内存，记录时间、客户端进程、工具、决策和数量。旧连接突然关闭时可能先收到一次 `disconnected`。重新调用状态会发起新的连接请求。未运行或未开启统一返回 `paste_not_running_or_disabled`，不会自动打开 App。

**批准预览即允许传输至多 80 个 Unicode 标量的原文，短条目可能已完整可见。** 板名、片段、查询和结果可能被客户端记录或发送给云端模型。撤销只阻止后续访问。建议创建专门的手动板并先检查内容。敏感词、凭证、助记词、路径等检测会误报和漏报。历史模型没有保留原始 pasteboard 的机密和瞬时标志，无法事后还原以前关闭采集过滤时遗漏的标记。MCP 不改变原有采集或 iCloud 行为，当前范围也可能含已同步到本机的条目。

## 数据边界和协议

- 签名的 Paste 二进制先判断 stdio 参数，子进程不创建 AppDelegate、仓库或采集器。仅处理逐行 UTF-8 JSON-RPC，单行上限 64 KiB，超限退出。客户端关闭 stdin 后退出。无 TCP、HTTP 或自动拉起。支持 [2026-07-28 发现](https://modelcontextprotocol.io/specification/2026-07-28/server/discover)、逐请求版本与能力、[stdio](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio) 和传统握手。仅声明 tools 能力。服务发现和工具列表使用私有缓存范围、TTL 0。工具调用返回 JSON 文本、isError，支持的版本同时返回 structuredContent。输入错误不回显参数。按顺序处理单连接请求，不实现模型采样、资源、订阅或进行中请求的异步取消。
- 首个工具调用才连接 App。私有目录按 UID 隔离，目录锁避免两个实例抢占，socket 权限 0600。双方以 getpeereid、LOCAL_PEERTOKEN 和 Security.framework 检查同一用户、有效签名及相同代码哈希。服务器随机生成会话凭证，只在已核验的 socket 传递，每个 IPC 帧均需匹配。stdio 调用方不能传入此凭证。批准针对本次进程连接，不依赖 clientInfo，不为同名进程继承授权。不能防止已控制本机账户或已批准 host 的攻击者读取其可访问的数据。
- 用户授权先于搜索。App 在后台扫描唯一仓库已发布的不可变快照，按采集顺序，按板成员关系、类型、日期、应用排除、敏感规则过滤，再做大小写和重音折叠。仅匹配可见预览，避免正文探测。只分享纯文本及无用户信息、查询和片段的 HTTP(S) 链接。含斜杠的非链接文本保守跳过。单条超过 8192 UTF-8 字节整条跳过。永不返回标题、设备、来源、富文本、总量或仓库 ID。只有允许的手动板会在 paste_list_pinboards 返回，收藏授权返回空列表。
- 日期使用 ISO 8601，start 含、end 不含。query 最长 128 个 Unicode 标量。分页默认 10 条，最多 20 条。将 nextCursor 作为 cursor 连同原参数提交。每次批准最多 512 个随机条目句柄，保留最近 32 个游标。已返回的可见前缀变化时拒绝旧游标。条目离开范围、正文改变或失去授权后旧句柄不可读。确认后及发送前重新检查权限、隐私状态和数据版本。授权过期用单调时钟判断。
- 每分钟最多接受 24 个连接尝试，同时最多 8 个连接，每个连接每分钟最多 60 次工具调用。未批准 90 秒到期，空闲约 5 分钟断开。拒绝越权、猜测、过期游标和正文拒绝均不暴露未授权项目是否存在。退出、暂停或撤销会关闭通道并取消正在扫描的任务。不会把授权、查询或结果存入历史或同步。P1 写操作仅见[需求](MCP_REQUIREMENTS.md)。

## 兼容性与验证

| 客户端或测试 | 协议 | 结果 |
| --- | --- | --- |
| Codex CLI 0.179.0，app-server 临时线程 | 2026-07-28，server/discover 和 tools/list、tools/call | 发现全部五个工具，实际读通隔离样本。未启动模型对话 |
| 两个独立 stdio 测试进程 | 2025-11-25，initialize 和 notifications/initialized | 收藏和手动板隔离、拒绝、并发、过期、断开通过 |
| 2025-06-18、2025-03-26 | Release 合成请求通过握手及工具发现 | 未用对应版本的真实客户端验证 |
| Claude、Inspector、其他图形客户端 | 未测 | 不作兼容承诺 |

本次运行通过 95 项 Swift 测试（其中 7 项 MCP）和 170 项简体中文原生隔离 UI 检查，另检查了设置页截图。Release 包含 arm64 与 x86_64，通过 codesign --verify --strict --deep。实际运行环境为 Apple Silicon。四种协议版本的 Release stdio 发现测试都只输出两条预期的 JSON-RPC 响应，stderr 为空。

Codex 的隔离测试证据如下。第一次对接因缺少 ttlMs 被拒，补齐发现和列表的缓存字段后通过。所有命令字样仅为测试数据。

```text
Codex discovery ['paste_get_entry', 'paste_list_entries', 'paste_list_pinboards', 'paste_search', 'paste_status']
Codex initial status {'authorized': False, 'enabled': True}
Codex authorized search git status --short
Codex cross-scope {'error': 'access_denied'}
Codex confirmed detail {'text': 'git status --short'}
```

在 Apple Silicon Mac 上使用以下命令复查。测试编译条件只用于专用包，禁止用于分发。测试包用随机 IPC 名、临时目录、具名 pasteboard、独立偏好域及假数据。脚本为 Codex 创建临时 HOME、CODEX_HOME 和工作目录，直接通过 app-server 的 mcpServerStatus/list 和 mcpServer/tool/call 调用。自动驱动本机授权控制器，未模拟鼠标点击。锁屏和加载失败使用测试开关，不会锁定电脑或破坏历史。并发检查验证面板搜索和模拟采集都能完成，未测长期负载或帧率。

```sh
swift test
xcodebuild -project Paste.xcodeproj -scheme Paste -configuration Debug \
  -derivedDataPath build/mcp-fixture -destination 'platform=macOS,arch=arm64' \
  ONLY_ACTIVE_ARCH=YES ARCHS=arm64 SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG MCP_FIXTURE' \
  PRODUCT_BUNDLE_IDENTIFIER=local.paste.mcpfixture build
python3 Scripts/test-mcp.py build/mcp-fixture/Build/Products/Debug/Paste.app/Contents/MacOS/Paste
```

隔离测试包使用本机 ad-hoc 签名。正式版 [v0.2.0 (5)](https://github.com/patrickstar-developer/Paste/releases/tag/v0.2.0) 从 fa647c4 构建，使用 Developer ID 签名并启用强化运行时。Apple 公证通过，票据已装订。公开下载件与本机 ZIP 逐字节一致，复验双架构签名、票据、Gatekeeper 和四版 stdio 工具发现均通过。没有增加 Node、Rust 或第三方 SDK 依赖。

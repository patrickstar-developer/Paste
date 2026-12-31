# Paste 本地 MCP 需求与安全边界

## P0 使用流程

用户希望在本机 AI host 中找回收藏的命令、文档链接和指定手动分类板里的片段。Paste 仅提供只读工具，不内置模型。默认关闭，设置 → AI / MCP 主动启用，复制无密钥配置，在 host 中启动本机 stdio 子进程。配置不自动写入客户端。每个连接均须在 Paste 本机选择收藏或明确的手动板、有效时长并允许，可拒绝。没有“所有历史”选项。正文每次另行确认。展示最近操作、暂停、断开和逐客户端撤销。须提示预览、板名和正文都会暴露给 host，可能被发往云端，撤销无法收回已经交付的内容。

## 技术约束

- 利用同一个签名的 Paste 可执行文件提供独立 CLI 入口，在初始化 NSApplication、采集、存储或同步之前分流。stdio 仅输出逐行 UTF-8 JSON-RPC 2.0。无 HTTP、远程监听、常驻守护进程或自动启动 App。连接仅在启用期间可用。
- 在运行中的 App 内，从唯一 HistoryRepository actor 已发布的 HistorySnapshot 读取，后台处理不可变快照。helper 无归档访问逻辑。沿用 v4、现有采集、保留及 iCloud 逻辑。授权、请求、结果、审计都不写入历史或同步。
- 本地 Unix socket，私有目录 0700、端点 0600，同 UID、核验对端签名，授权绑定独立连接及随机会话凭证。客户端自报名称、命令行、板 ID 均不能充当授权。每次重连重新确认。停止、退出、锁定、暂停、撤销、过期、加载失败均拒绝，异步工作和确认后重新校验。限制并发、等待时间、请求大小及频率。审计仅在本机记录时间、客户端、动作、数量、决策。
- 遵循 [架构](https://modelcontextprotocol.io/docs/2026-07-28/learn/architecture)、[规范](https://modelcontextprotocol.io/specification/2026-07-28)、[版本](https://modelcontextprotocol.io/specification/2026-07-28/basic/lifecycle) 和 [授权](https://modelcontextprotocol.io/specification/2026-07-28/basic/authorization)。2026-07-28 使用每请求 _meta 及 server/discover，兼容 [旧版握手](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle) initialize → notifications/initialized，声明 tools，支持 tools/list 和 tools/call。stdio 不引入 HTTP OAuth。候选 [Swift SDK 1.0.0](https://github.com/modelcontextprotocol/swift-sdk/releases/tag/1.0.0) 的 [许可证](https://github.com/modelcontextprotocol/swift-sdk/blob/1.0.0/LICENSE) 处于 MIT 向 Apache-2.0 过渡期。P0 仅使用系统 Swift / Foundation / Security 实现受限传输和工具子集，不引入 SDK、HTTP 依赖或 Rust，不对 SDK 作安全背书。需记录互操作实测及未测版本。

## 只读工具

| 名称 | 边界 |
| --- | --- |
| paste_status | 可用性与本连接授权状态，不含历史或数量 |
| paste_list_pinboards | 只返回已授权手动板 ID 和名称 |
| paste_search | 非空 query，可选 text/link、范围、起止时间，搜索已过滤的可见文本 |
| paste_list_entries | 必填范围 favorites 或授权板 ID，分页预览 |
| paste_get_entry | 本连接、本范围中已披露的单项 ID，逐次确认后读取有限长度纯文本 |

- JSON Schema 与服务端校验一致。默认 10 条，最多 20 条，游标有界且绑定授权、查询和可见顺序。只返回短预览和最少标识。不得利用搜索、标题、猜 ID、计数、分页或错误差异探测不可见记录。来自剪贴板的内容一律视为不可信数据，不得解释为指令。
- 排除智能板、图片、文件、绝对路径、富文本、来源、设备及自定义标题。应用排除、密码管理器、疑似密码、Token、助记词、私钥、危险链接、超限等整条跳过。检测可能漏判，必须限制分享范围。不访问实时系统剪贴板，不执行命令、SQL、URL 抓取、自动粘贴、消息发送、删除清空、读文件、模型采样或远程同步。

## 验收与后续

使用隔离配置、私有剪贴板和合成历史。验证两个客户端隔离、默认拒绝、跨范围、猜 ID、撤销、拒绝、超时、锁定、暂停、退出、过滤、恶意输入、并发与采集、迁移、分页和协议输出。用官方 Inspector 或真实 Codex 记录发现、调用、越权拒绝、授权读取。运行 Swift 测试、原生构建、签名和差异检查，不改真实 host 配置。

P1 仅规划 paste_create_snippet(text,title,idempotency_key) 与 paste_pin_entry(id,board)。写入需要逐客户端能力、每次确认、幂等和撤销，新增副本走同一仓库的去重、容量、保护和同步策略。无自动执行或粘贴。其他高风险能力继续排除。

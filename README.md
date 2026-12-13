<div align="center">
  <img src="docs/logo.png" width="120" alt="BuddyVPN">
  <h1>BuddyVPN</h1>
  <p><strong>macOS 上的开源免费节点客户端 —— 小巧、丝滑、零第三方依赖</strong></p>
  <p>A tiny native macOS proxy client that pulls free nodes from public GitHub subscriptions.</p>
</div>

<div align="center">

![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.8-F05138?logo=swift&logoColor=white)
![Size](https://img.shields.io/badge/App%20Size-2.0%20MB-5B8CFF)
![License](https://img.shields.io/badge/License-MIT-B07CFF)

</div>

---

## 这是什么

BuddyVPN 是一个**代理客户端**，不是 VPN 服务商。它本身不提供任何服务器，而是：

1. 从 GitHub 上公开的免费节点订阅仓库抓取节点；
2. 用自研的纯 Swift 协议内核在本地建立代理；
3. 提供一个原生主窗口，点一下就能连。

整个应用 **2.0 MB**，不依赖 Xcode、不依赖任何第三方二进制（协议栈全部自己实现，用的只有系统自带的 `Network.framework` 与 `CryptoKit`）。

> ⚠️ 免费节点来自第三方公开仓库，安全性、稳定性、可用性均不由本项目保证。请仅用于合法的学习与研究用途，遵守当地法律法规。

## 截图

<p align="center">
  <img src="docs/screenshots/06-main-usable.png" width="820"><br>
  <sub>「可用」标签页 —— 测速通过的节点全在这里，按延迟从快到慢</sub>
</p>

<p align="center">
  <img src="docs/screenshots/01-main-nodes.png" width="820"><br>
  <sub>「节点」标签页 —— 全部节点按可用性分组：可用 → 未测速 → 不可用（默认折叠）</sub>
</p>

<table>
<tr>
<td><img src="docs/screenshots/02-main-sources.png"><br><sub>订阅源</sub></td>
<td><img src="docs/screenshots/03-main-logs.png"><br><sub>连接日志</sub></td>
</tr>
<tr>
<td><img src="docs/screenshots/04-main-settings.png"><br><sub>设置</sub></td>
<td><img src="docs/screenshots/05-main-about.png"><br><sub>关于</sub></td>
</tr>
</table>

> 以上截图由 `BuddyVPN --snapshot` 用真实的 SwiftUI 界面离屏渲染生成，不是设计稿。

## 特性

- **Dock 图标应用** —— 启动即开主窗口，顶部有完整的应用菜单（连接 / 窗口）；关掉窗口连接不断，点 Dock 图标随时唤回
- **一键连接** —— 大圆环点一下连/断，连接时自动设置系统代理，断开自动还原
- **可用节点集中** —— 侧栏独立的「可用」标签页只放**真正验证过能连通**的节点，按延迟从快到慢排；「节点」页分成 可用 → 端口可达（未通过验证）→ 未测速 → 不可用（默认折叠）四组，死节点不会淹没列表
- **端到端验证** —— TCP 握手通只说明端口开着，免费节点里大量「端口通但密码/路径已失效」。BuddyVPN 会对可达节点真正建隧道发一次 HTTP 请求，只有跑通的才标记为「可用」
- **自动找节点** —— 内置 6 个持续更新的免费订阅源，并支持从 GitHub 搜索并发现新的订阅仓库
- **一键测速** —— 并发 TCP/TLS 握手测延迟，信号条 + 毫秒数直观显示，可自动选中最快节点
- **协议齐全** —— Shadowsocks / VLESS / Trojan / SOCKS5，TCP 与 WebSocket 传输，可选 TLS
- **混合端口** —— 同一个本地端口同时支持 SOCKS5 与 HTTP，手动配置浏览器/终端都很方便
- **实时流量** —— 窗口里有上下行速率曲线、累计流量、当前会话数
- **连接日志** —— 环形缓冲 800 条，可一键复制全部，排查问题很省事
- **零依赖内核** —— 协议实现全部是纯 Swift 源码，可读、可审计、可自行编译

## 协议支持

| 协议 | 加密 / 传输 | 状态 |
| --- | --- | --- |
| Shadowsocks (AEAD) | `aes-256-gcm`、`aes-128-gcm`、`chacha20-ietf-poly1305` | ✅ 已验证 |
| VLESS | TCP、WebSocket、可选 TLS | ✅ 已验证 |
| Trojan | TCP、WebSocket + TLS | ✅ 已验证 |
| SOCKS5 上游 | 无认证 / 用户名密码（RFC 1929） | ✅ 已验证 |

**明确不支持**（解析时会跳过并给出提示，不会假装能连）：

- REALITY / uTLS 指纹 —— 需要浏览器指纹伪装
- XTLS flow、VMess
- Hysteria / Hysteria2 —— 基于 QUIC
- gRPC、xhttp、httpupgrade 传输
- Shadowsocks 流式加密（`aes-256-cfb` 等）与 SIP003 插件

## 快速开始

**环境**：macOS 13+，Xcode Command Line Tools（`xcode-select --install`）。不需要完整 Xcode。

```bash
git clone https://github.com/yanglichuan/buddy-vpn.git
cd buddy-vpn
./build.sh run          # 编译 + 打包 + 启动
```

构建产物是 `build/BuddyVPN.app`（约 2 MB，ad-hoc 签名，本机可直接运行）。

其它构建命令：

```bash
./build.sh              # release 构建
./build.sh debug        # debug 构建（-Onone -g）
./build.sh clean        # 清理 build/
```

首次运行时因为是 ad-hoc 签名，macOS 可能提示"无法验证开发者"，在「系统设置 → 隐私与安全性」里点"仍要打开"即可。

## 使用

1. 启动后自动弹出主窗口（Dock 里也有图标）
2. 点 **抓取节点** —— 并发拉取所有启用的订阅源
3. 点 **测速并验证** —— 先 TCP 测延迟，再对可达节点做端到端验证；真正能用的会自动集中到「可用」标签页
4. 点左侧栏的 **连接**（或顶部菜单「连接 → 连接 / 断开」，⌘D）—— 开启「连接时自动设置系统代理」后，整个系统走代理
5. 想换节点，直接在列表里点另一个；连接中切换会自动重连

主窗口左侧有 6 个标签页：节点、可用、订阅源、日志、设置、关于。关掉窗口不会断开连接，点 Dock 图标随时唤回；⌘Q 退出时会自动恢复系统代理。

### 手动使用代理

不开系统代理也可以手动指定（端口在设置里改，默认 `1080`）：

```bash
# curl
curl -x socks5h://127.0.0.1:1080 https://example.com
curl -x http://127.0.0.1:1080 https://example.com

# 终端
export https_proxy=http://127.0.0.1:1080
export all_proxy=socks5h://127.0.0.1:1080
```

同一个端口会自动识别 SOCKS5 与 HTTP，不需要开两个。

## 节点来源

### 内置订阅源

| 仓库 | 文件 |
| --- | --- |
| `free-nodes/v2rayfree` | `main/sub` |
| `Barabama/FreeNodes` | `main/nodes/clashnode.txt` |
| `Barabama/FreeNodes` | `main/nodes/clashmeta.txt` |
| `snakem982/proxypool` | `main/source/v2ray-2.txt` |
| `Pawdroid/Free-servers` | `main/sub` |
| `zhuhaiuk/free-nodes` | `main/nodes.txt` |

抓取时会并发请求，结果按 `协议 + 地址 + 端口 + 凭据` 的稳定哈希去重，不支持的协议会被跳过并计数。

### 从 GitHub 发现新源

「订阅源」页点 **从 GitHub 发现新源**，会做三件事：

1. 拉取一份公开的订阅源聚合清单；
2. 用 GitHub Search API 搜索候选仓库；
3. 遍历仓库文件树，筛选出看起来像订阅文本的文件（`sub`、`nodes`、`v2ray`、`clash` 等命名特征 + 内容嗅探）。

发现到的源会加入列表，由你决定是否勾选启用。也可以在输入框里粘贴任意订阅地址手动添加。

### 支持的订阅格式

- `ss://`（新式与旧式整体 base64）
- `vless://`
- `trojan://`
- `socks5://`
- base64 编码的上述任意组合、纯文本多行列表

## 架构

```
Sources/
├── main.swift              入口 + CLI 分发
├── Models/Node.swift       节点 / 协议 / 订阅源数据模型
├── Core/
│   ├── Stream.swift            流抽象、TCP/TLS 拨号、缓冲读取器、地址编码
│   ├── ShadowsocksStream.swift SS AEAD：EVP_BytesToKey + HKDF-SHA1 + AES-GCM/ChaCha20
│   ├── WebSocketStream.swift   RFC 6455 客户端（掩码、分片、ping/pong）
│   ├── Outbound.swift          VLESS / Trojan / SOCKS5 上游握手
│   ├── SHA224.swift            纯 Swift SHA-224（Trojan 密码哈希，CryptoKit 没有）
│   ├── NodeParser.swift        订阅文本与分享链接解析、协议能力过滤
│   ├── SubscriptionManager.swift  订阅抓取、聚合发现、GitHub 搜索
│   ├── ProxyServer.swift       本地 mixed 端口（SOCKS5 + HTTP 同端口）
│   ├── SystemProxy.swift       networksetup 切换 + 备份还原
│   ├── LatencyTester.swift     并发测速（TCP/TLS 握手）
│   ├── NodeVerifier.swift      端到端验证（真正建隧道发 HTTP 请求）
│   └── Log.swift               环形缓冲日志
├── UI/
│   ├── AppState.swift      全局状态、持久化、连接编排、节点分组
│   ├── Theme.swift         配色、格式化、离屏渲染开关
│   ├── Components.swift    徽章、连接圆环、速度曲线、节点行…
│   └── MainWindowView.swift 主窗口（6 个标签页）
└── App/
    ├── AppDelegate.swift   Dock 图标、顶部菜单、窗口管理、退出还原
    ├── SelfTest.swift      协议一致性 / 密码学 / 端到端自检
    └── Snapshot.swift      用 ImageRenderer 渲染 README 截图
```

数据流：

```
订阅源 ──► NodeParser ──► [Node] ──► LatencyTester
                                        │
                              AppState.connect(node)
                                        │
                              ProxyServer (127.0.0.1:1080)
                                 ├─ SOCKS5 ─┐
                                 └─ HTTP ───┴─► Outbound ──► SS / VLESS / Trojan / SOCKS5
```

## 验证

协议实现不是"写完就完"，内置了三套自检：

```bash
# 1. 密码学：密钥派生与 OpenSSL / hashlib 交叉比对
./build/BuddyVPN --crypto

# 2. 协议一致性：与本机 sing-box 服务端逐协议对打
#    每种协议都穿过 SOCKS5 / HTTP CONNECT / 普通 HTTP 三条本地入口
./build/BuddyVPN --protocheck

# 3. 端到端：抓取公网节点并尝试真实连接
./build/BuddyVPN --selftest

# 4. 对本机已抓取的节点批量做端到端验证，列出真正能用的
./build/BuddyVPN --verify 300
```

`--protocheck` 的覆盖矩阵（6/6 通过）：

| 协议 | SOCKS5 入口 | HTTP CONNECT | 普通 HTTP |
| --- | --- | --- | --- |
| SS `aes-256-gcm` | ✅ | ✅ | ✅ |
| SS `chacha20-ietf-poly1305` | ✅ | ✅ | ✅ |
| VLESS over WS | ✅ | ✅ | ✅ |
| VLESS over TCP | ✅ | ✅ | ✅ |
| Trojan over WS+TLS | ✅ | ✅ | ✅ |
| Trojan over TCP+TLS | ✅ | ✅ | ✅ |

重新生成截图：

```bash
./build/BuddyVPN --snapshot docs/screenshots
```

重新生成图标：

```bash
swift scripts/make_icon.swift
```

## 已知限制

- **免费节点大部分是死的** —— 这是数据源的问题，不是客户端的问题。实测 515 个节点里 TCP 端口可达的约 328 个，但**端到端验证真正能用的只有一成左右**（实测 120 个中 13 个）。请以「可用」标签页为准。
- **不支持 REALITY / Hysteria / gRPC** —— 见上方协议表。解析时会跳过，不会静默失败。
- **系统代理只处理 HTTP(S)** —— 这是 `networksetup` 系统代理的固有行为，不影响 UDP。需要全局接管请自行配合 TUN 类工具。
- **未做 Developer ID 签名与公证** —— 分发给他人需要自行签名，否则对方需要在「隐私与安全性」里手动放行。
- **没有规则分流** —— 全局走代理，没有 PAC / 分流规则。

## 安全说明

- 本项目**不提供任何服务器、不出售任何服务、不收集任何用户数据**。所有状态（节点、设置、日志）只保存在本机 `~/Library/Application Support/BuddyVPN/`。
- 订阅源是公开的 GitHub 仓库，节点由第三方运营。**你通过这些节点发出的流量可能被第三方观察或篡改**，请勿在不可信节点上处理敏感信息。
- 系统代理的开启需要管理员授权（`networksetup`），BuddyVPN 会在连接前备份原设置、断开或退出时还原。
- 源码全部开放，协议实现没有黑盒，欢迎审计。

## 贡献

欢迎 PR。几个方向：

- 新协议支持（REALITY / Hysteria2 / VMess）
- 规则分流 / PAC
- 节点订阅源补充
- Developer ID 签名与公证流程

提交前请确保 `./build.sh` 通过，且 `--crypto` 无回归。

## License

[MIT](LICENSE) © BuddyVPN contributors

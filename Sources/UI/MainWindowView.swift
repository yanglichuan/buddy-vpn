import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case nodes = "节点"
    case usable = "可用"
    case sources = "订阅源"
    case logs = "日志"
    case settings = "设置"
    case about = "关于"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .nodes: return "list.bullet.rectangle"
        case .usable: return "checkmark.seal.fill"
        case .sources: return "antenna.radiowaves.left.and.right"
        case .logs: return "text.alignleft"
        case .settings: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

/// 主窗口
struct MainWindowView: View {

    @ObservedObject var state: AppState
    @Environment(\.isSnapshotRendering) private var isSnapshot
    @State private var tab: MainTab
    @State private var newSourceName = ""
    @State private var newSourceURL = ""
    /// 折叠的分组；「不可用」默认折叠，避免一堆死节点占满列表
    @State private var collapsedGroups: Set<String> = ["dead"]

    init(state: AppState, initialTab: MainTab = .nodes) {
        self.state = state
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.stroke).frame(width: 1)
            content
        }
        .frame(minWidth: 940, minHeight: 620)
        .background(Theme.bg)
    }

    // MARK: - 侧栏

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accentGradient)
                        .frame(width: 30, height: 30)
                    Image(systemName: "bolt.horizontal.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("BuddyVPN").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text("v1.0.0").font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ForEach(MainTab.allCases) { t in
                Button {
                    tab = t
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: t.icon)
                            .font(.system(size: 13))
                            .frame(width: 18)
                        Text(t.rawValue)
                            .font(.system(size: 13, weight: tab == t ? .semibold : .regular))
                        Spacer()
                        if t == .nodes && !state.nodes.isEmpty {
                            Text("\(state.nodes.count)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        if t == .usable {
                            Text("\(state.usableCount)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(state.usableCount > 0 ? Theme.green : Theme.textTertiary)
                        }
                    }
                    .foregroundStyle(tab == t ? Theme.textPrimary : Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tab == t ? Theme.panelHover : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
            }

            Spacer()

            // 连接状态卡片
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(state.status.isConnected ? Theme.green : Theme.textTertiary)
                        .frame(width: 7, height: 7)
                    Text(state.status.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                }
                if let node = state.currentNode {
                    Text(node.displayName)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Button {
                    state.toggle()
                } label: {
                    Text(state.status.isConnected ? "断开" : "连接")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(state.status.isConnected ? Theme.textPrimary : .white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(state.status.isConnected ? AnyShapeStyle(Theme.panel) : AnyShapeStyle(Theme.accentGradient))
                        )
                }
                .buttonStyle(.plain)
                .disabled(state.currentNode == nil && !state.status.isConnected)

                // 实时速率曲线
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.accent2)
                        Text(Format.speed(state.upSpeed))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(Format.speed(state.downSpeed))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.textSecondary)
                        Image(systemName: "arrow.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.accent1)
                    }
                    SpeedGraph(samples: state.speedHistory)
                        .frame(height: 34)
                }
                .padding(.top, 2)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
            .padding(10)
        }
        .frame(width: 210)
        .background(Theme.bg2)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .nodes: nodesTab
        case .usable: usableTab
        case .sources: sourcesTab
        case .logs: logsTab
        case .settings: settingsTab
        case .about: aboutTab
        }
    }

    // MARK: 节点

    /// 协议筛选胶囊（节点 / 可用 两个标签页共用）
    @ViewBuilder
    private var protocolChips: some View {
        ForEach(ProxyProtocol.allCases) { p in
            let active = state.protocolFilter == p
            Button {
                state.protocolFilter = active ? nil : p
            } label: {
                Text(p.shortName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(active ? Color.black : Color(hex: p.accentHex))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(active ? Color(hex: p.accentHex) : Color(hex: p.accentHex).opacity(0.14)))
            }
            .buttonStyle(.plain)
        }
    }

    private var nodesTab: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    StatTile(title: "节点总数", value: "\(state.nodes.count)")
                    StatTile(title: "可达", value: "\(state.aliveCount)", accent: Theme.green)
                    StatTile(title: "已连接", value: state.status.isConnected ? "是" : "否",
                             accent: state.status.isConnected ? Theme.green : Theme.textSecondary)
                    StatTile(title: "活跃连接", value: "\(state.sessionCount)")
                    StatTile(title: "上传", value: Format.total(state.totalUp), accent: Theme.accent2)
                    StatTile(title: "下载", value: Format.total(state.totalDown), accent: Theme.accent1)
                }

                HStack(spacing: 10) {
                    SearchField(text: $state.searchText)
                        .frame(maxWidth: 320)
                    protocolChips
                    Spacer()
                    IconButton(systemName: "arrow.clockwise", title: "抓取节点",
                               spinning: state.isFetching, disabled: state.isFetching) {
                        state.refreshNodes()
                    }
                    IconButton(systemName: "gauge.with.dots.needle.33percent", title: "测速并验证",
                               spinning: state.isTesting, disabled: state.isTesting || state.nodes.isEmpty) {
                        state.testAllLatencies()
                    }
                }
            }
            .padding(16)

            Rectangle().fill(Theme.stroke).frame(height: 1)

            if state.filteredNodes.isEmpty {
                emptyState
            } else if isSnapshot {
                VStack(spacing: 2) { nodeRows(limit: 7) }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) { nodeRows(limit: 400) }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    // MARK: 可用（只放能连的节点）

    private var usableTab: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    StatTile(title: "可用节点", value: "\(state.usableCount)", accent: Theme.green)
                    StatTile(title: "端口可达", value: "\(state.aliveCount)")
                    StatTile(title: "已测速", value: "\(state.testedCount)")
                    StatTile(title: "节点总数", value: "\(state.nodes.count)")
                    StatTile(title: "活跃连接", value: "\(state.sessionCount)")
                    StatTile(title: "下载", value: Format.total(state.totalDown), accent: Theme.accent1)
                }

                HStack(spacing: 10) {
                    SearchField(text: $state.searchText)
                        .frame(maxWidth: 320)
                    protocolChips
                    Spacer()
                    IconButton(systemName: "arrow.clockwise", title: "抓取节点",
                               spinning: state.isFetching, disabled: state.isFetching) {
                        state.refreshNodes()
                    }
                    IconButton(systemName: "gauge.with.dots.needle.33percent", title: "测速并验证",
                               spinning: state.isTesting, disabled: state.isTesting || state.nodes.isEmpty) {
                        state.testAllLatencies()
                    }
                }
            }
            .padding(16)

            Rectangle().fill(Theme.stroke).frame(height: 1)

            if state.usableNodes.isEmpty {
                usableEmptyState
            } else if isSnapshot {
                VStack(spacing: 2) {
                    ForEach(state.usableNodes.prefix(7)) { node in nodeRow(node) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(state.usableNodes.prefix(400)) { node in nodeRow(node) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var usableEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: state.isTesting ? "gauge.with.dots.needle.33percent" : "checkmark.seal")
                .font(.system(size: 34))
                .foregroundStyle(Theme.textTertiary)
            Text(state.isVerifying ? "正在逐个验证能否真正连通…"
                 : (state.isTesting ? "正在测速…" : "还没有可用节点"))
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
            Text(state.nodes.isEmpty ? "先抓取节点，再测速"
                 : "只有真正能连通网络的节点才会出现在这里")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
            if !state.isTesting && !state.nodes.isEmpty {
                Button {
                    state.testAllLatencies()
                } label: {
                    Text("测速并验证")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Theme.accentGradient))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func nodeRows(limit: Int) -> some View {
        let groups = state.nodeGroups
        if isSnapshot {
            // 截图只画可用节点
            ForEach(groups.usable.prefix(limit)) { node in nodeRow(node) }
        } else {
            groupSection(id: "usable", title: "可用", nodes: groups.usable,
                         accent: Theme.green, limit: limit, collapsible: false)
            groupSection(id: "reachable", title: "端口可达（未通过验证）", nodes: groups.reachable,
                         accent: Theme.amber, limit: limit)
            groupSection(id: "untested", title: "未测速", nodes: groups.untested,
                         accent: Theme.textSecondary, limit: limit)
            groupSection(id: "dead", title: "不可用", nodes: groups.dead,
                         accent: Theme.red, limit: limit)
        }
    }

    @ViewBuilder
    private func groupSection(id: String,
                              title: String,
                              nodes: [Node],
                              accent: Color,
                              limit: Int,
                              collapsible: Bool = true) -> some View {
        if !nodes.isEmpty {
            let isCollapsed = collapsedGroups.contains(id)
            Button {
                guard collapsible else { return }
                if isCollapsed { collapsedGroups.remove(id) } else { collapsedGroups.insert(id) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 10)
                    Circle().fill(accent).frame(width: 6, height: 6)
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Text("\(nodes.count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!collapsible)

            if !isCollapsed {
                ForEach(nodes.prefix(limit)) { node in nodeRow(node) }
            }
        }
    }

    @ViewBuilder
    private func nodeRow(_ node: Node) -> some View {
        NodeRow(node: node,
                isSelected: state.selectedNodeID == node.key,
                isConnected: state.status.isConnected && state.selectedNodeID == node.key,
                showSource: true) {
            state.connect(to: node)
        }
        .contextMenu {
            Button("连接") { state.connect(to: node) }
            Button("测速") { state.testOne(node) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: state.isFetching ? "arrow.triangle.2.circlepath" : "antenna.radiowaves.left.and.right")
                .font(.system(size: 34))
                .foregroundStyle(Theme.textTertiary)
            Text(state.isFetching ? "正在从 GitHub 抓取节点…" : "还没有节点")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
            if !state.isFetching {
                Button {
                    state.refreshNodes()
                } label: {
                    Text("立即抓取")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Theme.accentGradient))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 订阅源

    private var sourcesTab: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("订阅源")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("节点来自 GitHub 上的公开订阅仓库。勾选后点「抓取节点」即可更新。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)

                HStack(spacing: 8) {
                    PlainField(placeholder: "名称（可选）", text: $newSourceName, width: 160)
                    PlainField(placeholder: "订阅地址 https://…", text: $newSourceURL)

                    IconButton(systemName: "plus", title: "添加", disabled: newSourceURL.isEmpty) {
                        state.addSource(name: newSourceName, url: newSourceURL)
                        newSourceName = ""
                        newSourceURL = ""
                    }
                    IconButton(systemName: "sparkle.magnifyingglass", title: "从 GitHub 发现新源",
                               spinning: state.isDiscovering, disabled: state.isDiscovering) {
                        state.discoverSources()
                    }
                }
            }
            .padding(16)

            Rectangle().fill(Theme.stroke).frame(height: 1)

            if isSnapshot {
                VStack(spacing: 6) {
                    ForEach(state.sources) { s in sourceRow(s) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(state.sources) { s in sourceRow(s) }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func sourceRow(_ s: SubscriptionSource) -> some View {
        HStack(spacing: 10) {
            Button {
                state.toggleSource(s)
            } label: {
                Image(systemName: s.enabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(s.enabled ? Theme.accent1 : Theme.textTertiary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(s.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    if s.builtIn {
                        Pill(text: "内置", color: Theme.textTertiary)
                    }
                }
                Text(s.url)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let err = s.lastError {
                    Text("✗ \(err)")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.red)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                Text("\(s.nodeCount) 个节点")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(s.nodeCount > 0 ? Theme.green : Theme.textTertiary)
                if s.skippedCount > 0 {
                    Text("跳过 \(s.skippedCount)")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
                if let d = s.lastFetched {
                    Text(Self.fmt.string(from: d))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
            }

            if !s.builtIn {
                Button {
                    state.removeSource(s)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    // MARK: 日志

    private var logsTab: some View {
        VStack(spacing: 0) {
            HStack {
                Text("连接日志")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                IconButton(systemName: "doc.on.doc", title: "复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.exportLogs(), forType: .string)
                }
                IconButton(systemName: "trash", title: "清空") {
                    state.clearLogs()
                }
            }
            .padding(16)

            Rectangle().fill(Theme.stroke).frame(height: 1)

            if isSnapshot {
                VStack(alignment: .leading, spacing: 3) { logRows(limit: 14) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) { logRows(limit: 800) }
                }
            }
        }
    }

    @ViewBuilder
    private func logRows(limit: Int) -> some View {
        ForEach(state.logs.reversed().prefix(limit)) { entry in
            HStack(alignment: .top, spacing: 8) {
                Text(Self.timeFmt.string(from: entry.date))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                Text(entry.message)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(hex: entry.level.color))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
    }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: 设置

    private var settingsTab: some View {
        Group {
        if isSnapshot {
            settingsContent
        } else {
            ScrollView { settingsContent }
        }
        }
    }

    @ViewBuilder
    private var settingsContent: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text("设置")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)

                settingCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("本地代理端口")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textPrimary)
                                Text("同一端口同时支持 SOCKS5 与 HTTP")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            Spacer()
                            NumberStepper(value: $state.settings.port, range: 1024...65535)
                        }

                        Divider().overlay(Theme.stroke)

                        SwitchToggle(isOn: $state.settings.setSystemProxy) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("连接时自动设置系统代理")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textPrimary)
                                Text("需要管理员授权；断开时自动恢复原设置")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }

                        Divider().overlay(Theme.stroke)

                        SwitchToggle(isOn: $state.settings.autoSelectFastest) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("测速后自动选中最快节点")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textPrimary)
                                Text("仅在未连接时生效")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }

                        Divider().overlay(Theme.stroke)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("单次测速节点数上限")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textPrimary)
                                Text("节点很多时不必全测")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            Spacer()
                            NumberStepper(value: $state.settings.maxLatencyTest, range: 10...1000, step: 10)
                        }
                    }
                }

                settingCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("手动使用")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Text("不开启系统代理也可以手动指定：")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                        Text("SOCKS5  127.0.0.1:\(state.settings.port)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.textPrimary)
                            .textSelection(.enabled)
                        Text("HTTP    127.0.0.1:\(state.settings.port)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.textPrimary)
                            .textSelection(.enabled)
                    }
                }

                Button {
                    state.persist()
                } label: {
                    Text("保存设置")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Theme.accentGradient))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(20)
    }

    private func settingCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
    }

    // MARK: 关于

    private var aboutTab: some View {
        Group {
        if isSnapshot {
            aboutContent
        } else {
            ScrollView { aboutContent }
        }
        }
    }

    @ViewBuilder
    private var aboutContent: some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Theme.accentGradient)
                            .frame(width: 56, height: 56)
                        Image(systemName: "bolt.horizontal.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("BuddyVPN")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("v1.0.0 · 纯 Swift 原生代理客户端")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }

                settingCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("已实现")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        ForEach(["Shadowsocks AEAD（aes-256-gcm / aes-128-gcm / chacha20-ietf-poly1305）",
                                 "VLESS（TCP / WebSocket，TLS）",
                                 "Trojan（TCP / WebSocket，TLS）",
                                 "SOCKS5 上游",
                                 "本地 mixed 端口：SOCKS5 + HTTP（含 CONNECT）",
                                 "系统代理一键切换与恢复"], id: \.self) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.green)
                                Text(line)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }

                settingCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("暂不支持")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        ForEach(["REALITY（需要 uTLS 指纹伪装）",
                                 "Hysteria / Hysteria2（QUIC）",
                                 "gRPC / xhttp / httpupgrade 传输",
                                 "XTLS flow、VMess",
                                 "Shadowsocks 流式加密（aes-*-cfb / rc4-md5）"], id: \.self) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "minus.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                                Text(line)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }

                settingCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("安全提示")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.amber)
                        Text("免费节点由 GitHub 上的匿名第三方提供，服务器端可以看到你的明文流量（TLS 加密的除外）。不要用免费节点登录重要账号、传输敏感数据。本软件不提供任何节点服务，只是一个客户端。")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(20)
    }
}

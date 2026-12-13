import SwiftUI

/// 菜单栏弹出面板
struct MenuBarView: View {

    @ObservedObject var state: AppState
    var onOpenMainWindow: () -> Void
    var onQuit: () -> Void
    @Environment(\.isSnapshotRendering) private var isSnapshot

    var body: some View {
        VStack(spacing: 0) {
            header
            orbSection
            speedCard
            filterBar
            nodeList
            bottomBar
        }
        .frame(width: 384, height: 640)
        .background(Theme.bg)
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.accentGradient)
                    .frame(width: 26, height: 26)
                Image(systemName: "bolt.horizontal.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
            }

            Text("BuddyVPN")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            Spacer()

            Pill(text: state.status.title,
                 color: statusColor,
                 filled: state.status.isConnected)

            IconButton(systemName: "macwindow.on.rectangle", action: onOpenMainWindow)
                .help("打开主窗口")
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var statusColor: Color {
        switch state.status {
        case .connected: return Theme.green
        case .connecting: return Theme.amber
        case .failed: return Theme.red
        case .disconnected: return Theme.textSecondary
        }
    }

    // MARK: - 连接

    private var orbSection: some View {
        VStack(spacing: 8) {
            ConnectOrb(status: state.status) {
                state.toggle()
            }

            if let node = state.currentNode {
                VStack(spacing: 4) {
                    Text(node.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        ProtocolBadge(proto: node.proto, compact: true)
                        Text(node.transportText)
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textTertiary)
                        Text("127.0.0.1:\(state.settings.port)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            } else {
                Text(state.status.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }

            if let err = state.lastError {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.amber)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 10)
    }

    // MARK: - 速度

    private var speedCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.accent2)
                    Text(Format.speed(state.upSpeed))
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.accent1)
                    Text(Format.speed(state.downSpeed))
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                }
            }

            SpeedGraph(samples: state.speedHistory)
                .frame(height: 46)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: - 筛选

    private var filterBar: some View {
        VStack(spacing: 8) {
            SearchField(text: $state.searchText)
            HStack(spacing: 6) {
                chip("全部", nil)
                ForEach(ProxyProtocol.allCases) { p in
                    if let count = state.protocolCounts[p], count > 0 {
                        chip("\(p.shortName) \(count)", p)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func chip(_ title: String, _ proto: ProxyProtocol?) -> some View {
        let active = state.protocolFilter == proto
        return Button {
            state.protocolFilter = proto
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(active ? Color.black : Theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(active ? Theme.accent1 : Theme.panel))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 列表

    private var nodeList: some View {
        Group {
            if state.filteredNodes.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: state.isFetching ? "arrow.triangle.2.circlepath" : "antenna.radiowaves.left.and.right")
                        .font(.system(size: 26))
                        .foregroundStyle(Theme.textTertiary)
                    Text(state.isFetching ? "正在从 GitHub 抓取节点…" : "还没有节点")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                    if !state.isFetching {
                        Button {
                            state.refreshNodes()
                        } label: {
                            Text("立即抓取")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Theme.accentGradient))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isSnapshot {
                // ImageRenderer 不渲染 ScrollView 的内容，离屏时直接铺开
                VStack(spacing: 2) { nodeRows(limit: 3) }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) { nodeRows(limit: 200) }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func nodeRows(limit: Int) -> some View {
        ForEach(state.filteredNodes.prefix(limit)) { node in
            NodeRow(node: node,
                    isSelected: state.selectedNodeID == node.key,
                    isConnected: state.status.isConnected && state.selectedNodeID == node.key) {
                state.connect(to: node)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    // MARK: - 底部

    private var bottomBar: some View {
        HStack(spacing: 8) {
            IconButton(systemName: "arrow.clockwise",
                       title: "抓取",
                       spinning: state.isFetching,
                       disabled: state.isFetching) {
                state.refreshNodes()
            }
            IconButton(systemName: "gauge.with.dots.needle.33percent",
                       title: "测速",
                       spinning: state.isTesting,
                       disabled: state.isTesting || state.nodes.isEmpty) {
                state.testAllLatencies()
            }
            Spacer()
            IconButton(systemName: "power", title: "退出") {
                onQuit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.bg2)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.stroke), alignment: .top)
    }
}

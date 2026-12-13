import SwiftUI

// MARK: - 协议徽标

struct ProtocolBadge: View {
    let proto: ProxyProtocol
    var compact: Bool = false

    var body: some View {
        Text(proto.shortName)
            .font(.system(size: compact ? 9 : 10, weight: .semibold))
            .foregroundStyle(Color(hex: proto.accentHex))
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(
                Capsule().fill(Color(hex: proto.accentHex).opacity(0.14))
            )
    }
}

// MARK: - 延迟徽标

struct LatencyBadge: View {
    let node: Node

    var body: some View {
        HStack(spacing: 5) {
            if node.latency == nil {
                Text("—")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
            } else if node.alive == false {
                Text("超时")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.red.opacity(0.8))
            } else {
                HStack(spacing: 1.5) {
                    ForEach(0..<4) { i in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(i < (5 - node.latencyGrade) ? Theme.latencyColor(node.latencyGrade) : Color.white.opacity(0.12))
                            .frame(width: 3, height: CGFloat(5 + i * 3))
                    }
                }
                Text("\(node.latency ?? 0)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.latencyColor(node.latencyGrade))
                Text("ms")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(width: 62, alignment: .trailing)
    }
}

// MARK: - 连接按钮

struct ConnectOrb: View {
    let status: ConnectionStatus
    let action: () -> Void

    @State private var rotate = false
    @State private var pulse = false

    private var ringGradient: LinearGradient {
        status.isConnected ? Theme.connectedGradient : Theme.accentGradient
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                // 光晕
                Circle()
                    .fill(ringGradient)
                    .frame(width: 132, height: 132)
                    .blur(radius: 34)
                    .opacity(status.isConnected ? 0.55 : (status.isBusy ? 0.42 : 0.2))
                    .scaleEffect(pulse ? 1.1 : 0.94)

                // 外环
                Circle()
                    .stroke(ringGradient, lineWidth: 2.5)
                    .frame(width: 112, height: 112)
                    .opacity(0.9)

                // 连接中旋转弧
                if status.isBusy {
                    Circle()
                        .trim(from: 0, to: 0.22)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: 112, height: 112)
                        .rotationEffect(.degrees(rotate ? 360 : 0))
                        .animation(.linear(duration: 1.1).repeatForever(autoreverses: false), value: rotate)
                }

                // 内盘
                Circle()
                    .fill(
                        LinearGradient(colors: [Theme.panel, Theme.bg2],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    .frame(width: 94, height: 94)
                    .overlay(
                        Circle().strokeBorder(Theme.stroke, lineWidth: 1)
                    )

                Image(systemName: status.isConnected ? "bolt.horizontal.fill" : "power")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(status.isConnected ? AnyShapeStyle(Theme.connectedGradient)
                                                        : AnyShapeStyle(Theme.textSecondary))
            }
            .frame(width: 140, height: 140)
        }
        .buttonStyle(.plain)
        .onAppear {
            rotate = true
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

// MARK: - 速度曲线

struct SpeedGraph: View {
    let samples: [SpeedSample]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let peak = max(samples.map { max($0.up, $0.down) }.max() ?? 0, 4096)
            let downs = samples.map { $0.down }
            let ups = samples.map { $0.up }

            ZStack {
                if samples.count < 2 {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: h - 1))
                        p.addLine(to: CGPoint(x: w, y: h - 1))
                    }
                    .stroke(Theme.strokeStrong, lineWidth: 1)
                } else {
                    areaPath(downs, peak: peak, w: w, h: h)
                        .fill(LinearGradient(colors: [Theme.accent1.opacity(0.32), Theme.accent1.opacity(0.0)],
                                             startPoint: .top, endPoint: .bottom))
                    linePath(downs, peak: peak, w: w, h: h)
                        .stroke(Theme.accent1, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    linePath(ups, peak: peak, w: w, h: h)
                        .stroke(Theme.accent2.opacity(0.85), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                }
            }
        }
    }

    private func points(_ values: [Double], peak: Double, w: CGFloat, h: CGFloat) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let step = w / CGFloat(values.count - 1)
        return values.enumerated().map { i, v in
            let y = h - CGFloat(min(v / peak, 1.0)) * (h - 4) - 2
            return CGPoint(x: CGFloat(i) * step, y: y)
        }
    }

    private func linePath(_ values: [Double], peak: Double, w: CGFloat, h: CGFloat) -> Path {
        var p = Path()
        let pts = points(values, peak: peak, w: w, h: h)
        guard let first = pts.first else { return p }
        p.move(to: first)
        for pt in pts.dropFirst() { p.addLine(to: pt) }
        return p
    }

    private func areaPath(_ values: [Double], peak: Double, w: CGFloat, h: CGFloat) -> Path {
        var p = linePath(values, peak: peak, w: w, h: h)
        let pts = points(values, peak: peak, w: w, h: h)
        guard let first = pts.first, let last = pts.last else { return p }
        p.addLine(to: CGPoint(x: last.x, y: h))
        p.addLine(to: CGPoint(x: first.x, y: h))
        p.closeSubpath()
        return p
    }
}

// MARK: - 节点行

struct NodeRow: View {
    let node: Node
    let isSelected: Bool
    let isConnected: Bool
    var showSource: Bool = false
    let action: () -> Void

    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(node.flag.isEmpty ? "🌐" : node.flag)
                    .font(.system(size: 17))
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(node.displayName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if isConnected {
                            Circle()
                                .fill(Theme.green)
                                .frame(width: 6, height: 6)
                        }
                    }
                    HStack(spacing: 6) {
                        ProtocolBadge(proto: node.proto, compact: true)
                        Text(node.transportText)
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textTertiary)
                        Text(node.addressText)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if showSource {
                            Text("· \(node.source)")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                LatencyBadge(node: node)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Theme.panelHover : (hover ? Theme.panel.opacity(0.6) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Theme.accent1.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - 小组件

struct Pill: View {
    let text: String
    var color: Color = Theme.accent1
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(filled ? Color.black.opacity(0.85) : color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(filled ? color : color.opacity(0.14))
            )
    }
}

struct StatTile: View {
    let title: String
    let value: String
    var accent: Color = Theme.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1)
        )
    }
}

struct SearchField: View {
    @Binding var text: String
    var placeholder: String = "搜索节点名称 / 地址 / 来源"
    @Environment(\.isSnapshotRendering) private var isSnapshot

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            if isSnapshot {
                Text(text.isEmpty ? placeholder : text)
                    .font(.system(size: 12))
                    .foregroundStyle(text.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
            }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1)
        )
    }
}

/// 输入框。离屏渲染（截图）时 ImageRenderer 不画 TextField，降级为等价的静态文本。
struct PlainField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat?
    @Environment(\.isSnapshotRendering) private var isSnapshot

    var body: some View {
        Group {
            if isSnapshot {
                Text(text.isEmpty ? placeholder : text)
                    .font(.system(size: 12))
                    .foregroundStyle(text.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.panel))
        .frame(width: width)
    }
}

/// 开关。离屏渲染时 ImageRenderer 不画 Toggle，降级为自绘的开关外观。
struct SwitchToggle<Label: View>: View {
    @Binding var isOn: Bool
    @ViewBuilder let label: () -> Label
    @Environment(\.isSnapshotRendering) private var isSnapshot

    var body: some View {
        if isSnapshot {
            HStack {
                label()
                Spacer(minLength: 12)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.strokeStrong))
                        .frame(width: 38, height: 22)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 18, height: 18)
                        .padding(.horizontal, 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
        } else {
            Toggle(isOn: $isOn) { label() }
                .toggleStyle(.switch)
        }
    }
}

/// 数字步进器。离屏渲染时 ImageRenderer 不画 Stepper，降级为自绘外观。
struct NumberStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Int = 1
    @Environment(\.isSnapshotRendering) private var isSnapshot

    var body: some View {
        if isSnapshot {
            HStack(spacing: 8) {
                Text("\(value)")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                VStack(spacing: 2) {
                    Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(Theme.textTertiary)
            }
            .frame(width: 130, alignment: .trailing)
        } else {
            Stepper(value: $value, in: range, step: step) {
                Text("\(value)")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
            }
            .frame(width: 130)
        }
    }
}

struct IconButton: View {
    let systemName: String
    var title: String?
    var spinning: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 12, weight: .medium))
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(spinning ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                               value: spinning)
                if let title {
                    Text(title).font(.system(size: 12, weight: .medium))
                }
            }
            .foregroundStyle(disabled ? Theme.textTertiary : Theme.textSecondary)
            .padding(.horizontal, title == nil ? 8 : 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hover && !disabled ? Theme.panelHover : Theme.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hover = $0 }
    }
}

import AppKit
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var store: ProxyStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = store.language
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                Circle()
                    .fill(store.isRunning ? Color.green : Color.gray.opacity(0.5))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text("LiteProxy")
                        .font(.headline)
                    Text(store.statusMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if store.isRunning {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("↓ \(formatSpeed(store.traffic.down))")
                            .font(.system(.caption2, design: .monospaced))
                        Text("↑ \(formatSpeed(store.traffic.up))")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let err = store.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            // Open Dashboard Window button
            Button {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                HStack {
                    Image(systemName: "macwindow")
                    Text(tr("打开控制面板（节点 / 测速 / 排序）", "Open Dashboard (Nodes / Speed / Sort)"))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .background(Color.accentColor.opacity(0.12))
                .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .font(.caption)

            Divider()

            // Core Toggles
            VStack(spacing: 8) {
                Toggle(tr("代理内核", "Proxy Core"), isOn: Binding(
                    get: { store.isRunning },
                    set: { _ in store.toggleRunning() }
                ))
                Toggle(tr("系统代理 (跳过 Tailscale)", "System Proxy (Skip Tailscale)"), isOn: Binding(
                    get: { store.systemProxyEnabled },
                    set: { store.toggleSystemProxy($0) }
                ))
                HStack {
                    Toggle(tr("TUN 透明代理 (防 Tailscale 冲突)", "TUN Mode (Tailscale Safe)"), isOn: Binding(
                        get: { store.tunEnabled },
                        set: { store.toggleTun($0) }
                    ))
                    if !store.tunAuthorized {
                        Button(tr("授权", "Auth")) {
                            store.authorizeTunOnce()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            // Mode Picker
            Picker(tr("模式", "Mode"), selection: Binding(
                get: { store.mode },
                set: { store.updateMode($0) }
            )) {
                ForEach(ProxyMode.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Divider()

            // Profile Switcher
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tr("配置文件", "Profiles"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("导入...", "Import...")) { store.importProfile() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    Button(tr("目录", "Folder")) { store.openProfilesFolder() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }

                if store.profiles.isEmpty {
                    Text(tr("暂无配置，请点击“导入...”选择 YAML", "No profiles — click Import to add YAML"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(store.profiles) { profile in
                                Button {
                                    store.selectProfile(profile)
                                } label: {
                                    HStack {
                                        Image(systemName: store.selectedProfile?.id == profile.id ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(store.selectedProfile?.id == profile.id ? Color.accentColor : Color.secondary)
                                        Text(profile.name)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .font(.callout)
                            }
                        }
                    }
                    .frame(maxHeight: 110)
                }
            }

            // Nodes & Delay
            if store.isRunning && !store.groups.isEmpty {
                Divider()
                HStack {
                    Text(tr("节点切换", "Nodes"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("刷新", "Refresh")) {
                        Task { await store.refreshAll() }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    Button(tr("测速", "Ping")) {
                        store.testAllDelays()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.groups) { group in
                        if group.type == "Selector" {
                            HStack(spacing: 6) {
                                Text(group.name)
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 82, alignment: .leading)

                                Picker("", selection: Binding(
                                    get: { group.now },
                                    set: { newNode in
                                        if newNode != group.now {
                                            store.selectNode(group: group.name, node: newNode)
                                        }
                                    }
                                )) {
                                    ForEach(group.all, id: \.self) { node in
                                        Text(nodeDropdownLabel(node)).tag(node)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .controlSize(.small)
                            }
                        } else {
                            HStack(spacing: 6) {
                                Text(group.name)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 82, alignment: .leading)
                                Text(group.now)
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                    .lineLimit(1)
                                Spacer()
                                delayBadge(for: group.now)
                            }
                        }
                    }
                }
            }

            // Unlock Test Section
            if store.isRunning {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(tr("流媒体 / AI 解锁检测", "Streaming / AI Unlock"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.isTestingUnlock {
                            ProgressView()
                                .scaleEffect(0.55)
                                .frame(width: 14, height: 14)
                        } else {
                            Button(tr("开始检测", "Run Test")) {
                                store.runUnlockTest()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }

                    if let exit = store.exitInfo {
                        HStack(spacing: 6) {
                            Text("\(tr("出口", "Exit")): \(exit.ip) (\(exit.location))")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let clean = exit.cleanReport {
                                Spacer()
                                Text("\(clean.score)/100")
                                    .font(.system(.caption2, design: .monospaced).bold())
                                    .foregroundStyle(clean.score >= 85 ? .green : (clean.score >= 65 ? .orange : .red))
                            }
                        }
                    }

                    if !store.unlockResults.isEmpty {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                            ForEach(store.unlockResults) { item in
                                HStack(spacing: 4) {
                                    Text(item.name)
                                        .font(.caption2)
                                        .lineLimit(1)
                                    Spacer()
                                    unlockBadge(item.state)
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            // Footer
            HStack {
                Button(tr("复制代理", "Copy Env")) {
                    store.copyTerminalProxyCommand()
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Button(tr("日志", "Logs")) {
                    store.openLogFile()
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Spacer()

                Button(AppLanguage.isChinese ? "EN" : "中文") {
                    store.setLanguage(AppLanguage.isChinese ? .en : .zh)
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Button(tr("退出", "Quit")) {
                    store.stop()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(width: 310)
    }

    private func nodeDropdownLabel(_ node: String) -> String {
        if let ms = store.delays[node] {
            return ms < 0 ? "\(node) (\(tr("超时", "Timeout")))" : "\(node) (\(ms) ms)"
        }
        return node
    }

    @ViewBuilder
    private func delayBadge(for node: String) -> some View {
        if store.testingNodes.contains(node) {
            ProgressView()
                .scaleEffect(0.5)
                .frame(width: 16, height: 12)
        } else if let ms = store.delays[node] {
            if ms < 0 {
                Text(tr("超时", "Timeout"))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.red)
            } else {
                Text("\(ms) ms")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(ms < 180 ? .green : (ms < 350 ? .orange : .red))
            }
        }
    }

    @ViewBuilder
    private func unlockBadge(_ state: UnlockState) -> some View {
        switch state {
        case .unlocked(let text):
            Text(text)
                .font(.caption2)
                .foregroundStyle(.green)
        case .partial(let text):
            Text(text)
                .font(.caption2)
                .foregroundStyle(.orange)
        case .blocked(let text):
            Text(text)
                .font(.caption2)
                .foregroundStyle(.red)
        case .failed(let text):
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

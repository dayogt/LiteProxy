import AppKit
import SwiftUI

private struct NodeRow: Identifiable {
    let id: String
    let name: String
    let type: String
    let udp: Bool
    let isActive: Bool
    let alive: Bool
    /// nil = untested, -1 = timeout, >0 = ms
    let delay: Int?
    /// nil = untested, -1 = failed, >0 = bytes/sec
    let testedSpeed: Double?
    let liveUp: Int64
    let liveDown: Int64
    let connCount: Int
    let isTestingDelay: Bool
    let isTestingSpeed: Bool
    let targetGroup: String?

    /// Lower is better for ascending sort: 0 active, 1 ok, 2 untested, 3 timeout/dead
    var statusRank: Int {
        if isActive { return 0 }
        if let d = delay {
            return d > 0 ? 1 : 3
        }
        return alive ? 2 : 3
    }

    /// Ascending puts lowest positive ms first, untested/timeout at bottom
    var delaySortValue: Int {
        if let d = delay, d > 0 { return d }
        if delay == -1 { return Int.max - 1 }
        return Int.max
    }

    /// Descending puts fastest download first; untested/failed at bottom
    var testedSpeedSortValue: Double {
        if let s = testedSpeed, s > 0 { return s }
        if testedSpeed == -1 { return -1 }
        return -2
    }

    var liveSpeedTotal: Int64 {
        liveUp + liveDown
    }
}

struct DashboardView: View {
    @ObservedObject var store: ProxyStore

    @State private var selectedGroupID: String = "__ALL__"
    @State private var searchText: String = ""
    @State private var selectedRowID: String?
    @State private var sortOrder: [KeyPathComparator<NodeRow>] = [
        .init(\.delaySortValue, order: .forward)
    ]

    private var selectedGroup: ProxyGroupInfo? {
        guard selectedGroupID != "__ALL__" else { return nil }
        return store.groups.first { $0.id == selectedGroupID }
    }

    private var rows: [NodeRow] {
        let _ = store.language
        let nodeMap = Dictionary(uniqueKeysWithValues: store.nodes.map { ($0.name, $0) })
        let activeSet = Set(store.groups.map { $0.now })

        let candidateNames: [String]
        if let group = selectedGroup {
            candidateNames = group.all.filter { $0 != "DIRECT" && $0 != "REJECT" }
        } else if !store.nodes.isEmpty {
            candidateNames = store.nodes.map { $0.name }
        } else {
            candidateNames = Array(Set(store.groups.flatMap { $0.all }))
                .filter { $0 != "DIRECT" && $0 != "REJECT" }
                .sorted()
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let mapped: [NodeRow] = candidateNames.compactMap { name in
            let info = nodeMap[name]
            let type = info?.type ?? (store.groups.contains(where: { $0.name == name }) ? "Group" : "Proxy")
            if !query.isEmpty {
                let hay = "\(name) \(type)".lowercased()
                if !hay.contains(query) { return nil }
            }

            let isActive: Bool
            let targetGroup: String?
            if let g = selectedGroup {
                isActive = (g.now == name)
                targetGroup = (g.type == "Selector") ? g.name : nil
            } else {
                isActive = activeSet.contains(name)
                targetGroup = store.groups.first(where: { $0.type == "Selector" && $0.all.contains(name) })?.name
            }

            let live = store.liveSpeeds[name] ?? TrafficStats()
            return NodeRow(
                id: name,
                name: name,
                type: type,
                udp: info?.udp ?? false,
                isActive: isActive,
                alive: info?.alive ?? true,
                delay: store.delays[name],
                testedSpeed: store.testedSpeeds[name],
                liveUp: live.up,
                liveDown: live.down,
                connCount: store.activeConnCounts[name] ?? 0,
                isTestingDelay: store.testingNodes.contains(name),
                isTestingSpeed: store.testingSpeedNode == name,
                targetGroup: targetGroup
            )
        }

        return mapped.sorted(using: sortOrder)
    }

    var body: some View {
        let _ = store.language
        VStack(spacing: 0) {
            topBar
            Divider()
            HSplitView {
                sidebar
                    .frame(minWidth: 210, idealWidth: 235, maxWidth: 280)
                mainPane
                    .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, minHeight: 540)
        .onAppear {
            Task { await store.refreshAll() }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(store.isRunning ? Color.green : Color.gray.opacity(0.5))
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text("LiteProxy")
                        .font(.headline)
                    Text(store.statusMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider().frame(height: 24)

            Toggle(tr("内核", "Core"), isOn: Binding(
                get: { store.isRunning },
                set: { _ in store.toggleRunning() }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle(tr("系统代理", "Sys Proxy"), isOn: Binding(
                get: { store.systemProxyEnabled },
                set: { store.toggleSystemProxy($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack(spacing: 4) {
                Toggle("TUN", isOn: Binding(
                    get: { store.tunEnabled },
                    set: { store.toggleTun($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                if !store.tunAuthorized {
                    Button(tr("授权", "Auth")) {
                        store.authorizeTunOnce()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            Picker("", selection: Binding(
                get: { store.mode },
                set: { store.updateMode($0) }
            )) {
                ForEach(ProxyMode.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 165)

            Spacer()

            if store.isRunning {
                HStack(spacing: 10) {
                    Text("↓ \(formatSpeed(store.traffic.down))")
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize()
                    Text("↑ \(formatSpeed(store.traffic.up))")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }

            Picker("", selection: Binding(
                get: { store.language },
                set: { store.setLanguage($0) }
            )) {
                Text("中文").tag(AppLanguage.zh)
                Text("EN").tag(AppLanguage.en)
                Text(tr("自动", "Auto")).tag(AppLanguage.system)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 120)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Profiles
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tr("配置文件", "Profiles"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("导入", "Import")) { store.importProfile() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    Button(tr("目录", "Folder")) { store.openProfilesFolder() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }

                if store.profiles.isEmpty {
                    Text(tr("暂无配置", "No profiles"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("", selection: Binding(
                        get: { store.selectedProfile },
                        set: { if let p = $0 { store.selectProfile(p) } }
                    )) {
                        ForEach(store.profiles) { p in
                            Text(p.name).tag(Optional(p))
                        }
                    }
                    .labelsHidden()
                }
            }
            .padding(10)

            Divider()

            // Groups
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("策略组", "Proxy Groups"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)

                List(selection: $selectedGroupID) {
                    HStack {
                        Image(systemName: "globe")
                            .foregroundStyle(.secondary)
                        Text(tr("全部节点", "All Nodes"))
                        Spacer()
                        Text("\(store.nodes.count)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .tag("__ALL__")

                    ForEach(store.groups) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(group.name)
                                    .font(.callout)
                                    .lineLimit(1)
                                Spacer()
                                Text(group.type)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if !group.now.isEmpty {
                                Text(group.now)
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(group.id)
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()

            // Unlock Test
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tr("流媒体 / AI 解锁", "Unlock Test"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if store.isTestingUnlock {
                        ProgressView()
                            .scaleEffect(0.55)
                            .frame(width: 14, height: 14)
                    } else {
                        Button(tr("检测", "Test")) {
                            store.runUnlockTest()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(!store.isRunning)
                    }
                }

                if let exit = store.exitInfo {
                    Text("\(exit.ip) · \(exit.location)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !store.unlockResults.isEmpty {
                    VStack(spacing: 3) {
                        ForEach(store.unlockResults) { item in
                            HStack {
                                Text(item.name)
                                    .font(.caption2)
                                Spacer()
                                unlockText(item.state)
                            }
                        }
                    }
                }

                HStack {
                    Button(tr("查看日志", "View Logs")) {
                        store.openLogFile()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    Spacer()
                }
                .padding(.top, 2)
            }
            .padding(10)
        }
    }

    // MARK: - Main Node Table Pane

    private var mainPane: some View {
        VStack(spacing: 0) {
            if let err = store.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Spacer()
                    Button(tr("关闭", "Dismiss")) {
                        store.errorMessage = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            // Action Toolbar
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    TextField(tr("搜索节点或协议...", "Search node or protocol..."), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(6)
                .frame(maxWidth: 230)

                Text(tr("共 \(rows.count) 个节点", "\(rows.count) nodes"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    Task { await store.refreshAll() }
                } label: {
                    Label(tr("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)

                Button {
                    store.testDelays(for: rows.map { $0.name })
                } label: {
                    Label(tr("测延迟", "Test Delays"), systemImage: "bolt.horizontal")
                }
                .controlSize(.small)
                .disabled(!store.isRunning || rows.isEmpty)

                if store.isTestingSpeeds {
                    Button {
                        store.cancelSpeedTest()
                    } label: {
                        Label(tr("停止测速", "Stop Speed"), systemImage: "stop.circle")
                    }
                    .controlSize(.small)
                    .tint(.red)
                } else {
                    Button {
                        store.testSpeeds(for: rows.map { $0.name })
                    } label: {
                        Label(tr("测下载速度", "Speed Test"), systemImage: "speedometer")
                    }
                    .controlSize(.small)
                    .disabled(!store.isRunning || rows.isEmpty)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if !store.isRunning {
                VStack(spacing: 10) {
                    Image(systemName: "bolt.shield")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text(tr("代理内核未启动", "Proxy core is not running"))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Button(tr("立即启动内核", "Start Core")) {
                        Task { await store.start() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(rows, selection: $selectedRowID, sortOrder: $sortOrder) {
                    TableColumn(tr("状态", "Status"), value: \.statusRank) { row in
                        HStack(spacing: 5) {
                            Circle()
                                .fill(statusColor(for: row))
                                .frame(width: 8, height: 8)
                            if row.isActive {
                                Text(tr("使用中", "Active"))
                                    .font(.caption2.bold())
                                    .foregroundStyle(Color.accentColor)
                            } else if let d = row.delay, d > 0 {
                                Text(tr("在线", "Online"))
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            } else if row.delay == -1 {
                                Text(tr("超时", "Timeout"))
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            } else {
                                Text(tr("未测", "Idle"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .width(min: 66, ideal: 76, max: 90)

                    TableColumn(tr("节点名称", "Node"), value: \.name) { row in
                        HStack(spacing: 6) {
                            Text(row.name)
                                .font(.callout)
                                .fontWeight(row.isActive ? .semibold : .regular)
                                .lineLimit(1)
                            Text(row.type)
                                .font(.system(size: 10))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15))
                                .cornerRadius(4)
                            if row.udp {
                                Text("UDP")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .width(min: 180, ideal: 260)

                    TableColumn(tr("延迟", "Delay"), value: \.delaySortValue) { row in
                        if row.isTestingDelay {
                            ProgressView()
                                .scaleEffect(0.5)
                                .frame(width: 16, height: 14)
                        } else if let ms = row.delay {
                            if ms < 0 {
                                Text(tr("超时", "Timeout"))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.red)
                            } else {
                                Text("\(ms) ms")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(ms < 180 ? .green : (ms < 350 ? .orange : .red))
                            }
                        } else {
                            Text("—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 66, ideal: 78, max: 95)

                    TableColumn(tr("下载测速", "Download"), value: \.testedSpeedSortValue) { row in
                        if row.isTestingSpeed {
                            ProgressView()
                                .scaleEffect(0.5)
                                .frame(width: 16, height: 14)
                        } else if let spd = row.testedSpeed {
                            if spd < 0 {
                                Text(tr("失败", "Failed"))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.red)
                            } else {
                                Text(formatSpeed(spd))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(spd > 5 * 1024 * 1024 ? .green : (spd > 1024 * 1024 ? .orange : .primary))
                            }
                        } else {
                            Text("—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 84, ideal: 96, max: 115)

                    TableColumn(tr("实时速率", "Live Speed"), value: \.liveSpeedTotal) { row in
                        if row.liveDown > 0 || row.liveUp > 0 || row.connCount > 0 {
                            HStack(spacing: 4) {
                                Text("↓\(formatSpeed(row.liveDown))")
                                    .font(.system(.caption2, design: .monospaced))
                                if row.connCount > 0 {
                                    Text("(\(row.connCount))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 92, ideal: 110, max: 135)

                    TableColumn(tr("操作", "Actions")) { row in
                        HStack(spacing: 6) {
                            Button {
                                store.testDelay(for: row.name)
                            } label: {
                                Image(systemName: "bolt.horizontal")
                            }
                            .buttonStyle(.borderless)
                            .help(tr("测延迟", "Test Delay"))

                            Button {
                                store.testSpeed(for: row.name)
                            } label: {
                                Image(systemName: "speedometer")
                            }
                            .buttonStyle(.borderless)
                            .disabled(store.isTestingSpeeds)
                            .help(tr("测下载速度", "Test Download Speed"))

                            if let grp = row.targetGroup {
                                Button {
                                    store.selectNode(group: grp, node: row.name)
                                } label: {
                                    Image(systemName: row.isActive ? "checkmark.circle.fill" : "checkmark.circle")
                                        .foregroundStyle(row.isActive ? Color.accentColor : Color.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help(tr("切换到此节点", "Use This Node"))
                            }
                        }
                    }
                    .width(min: 76, ideal: 86, max: 96)
                }
                .contextMenu(forSelectionType: String.self) { items in
                    if let name = items.first, let row = rows.first(where: { $0.id == name }) {
                        if let grp = row.targetGroup {
                            Button(tr("使用此节点", "Use This Node")) {
                                store.selectNode(group: grp, node: row.name)
                            }
                        }
                        Button(tr("测延迟", "Test Delay")) {
                            store.testDelay(for: row.name)
                        }
                        Button(tr("测下载速度", "Test Download Speed")) {
                            store.testSpeed(for: row.name)
                        }
                    }
                } primaryAction: { items in
                    if let name = items.first,
                       let row = rows.first(where: { $0.id == name }),
                       let grp = row.targetGroup {
                        store.selectNode(group: grp, node: row.name)
                    }
                }
            }
        }
    }

    private func statusColor(for row: NodeRow) -> Color {
        if row.isActive { return .accentColor }
        if let d = row.delay {
            return d > 0 ? .green : .red
        }
        return row.alive ? .gray.opacity(0.6) : .red
    }

    @ViewBuilder
    private func unlockText(_ state: UnlockState) -> some View {
        switch state {
        case .unlocked(let text):
            Text(text).font(.caption2).foregroundStyle(.green)
        case .partial(let text):
            Text(text).font(.caption2).foregroundStyle(.orange)
        case .blocked(let text):
            Text(text).font(.caption2).foregroundStyle(.red)
        case .failed(let text):
            Text(text).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

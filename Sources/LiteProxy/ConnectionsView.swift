import SwiftUI

struct ConnectionsView: View {
    @ObservedObject var store: ProxyStore
    @State private var searchText = ""
    @State private var selectedConnID: String?

    private var filtered: [ConnectionSample] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.activeConnections }
        return store.activeConnections.filter { c in
            c.host.lowercased().contains(q)
            || c.rule.lowercased().contains(q)
            || c.node.lowercased().contains(q)
            || c.process.lowercased().contains(q)
        }
    }

    var body: some View {
        let _ = store.language
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    TextField(tr("搜索域名 / 规则 / 节点 / 进程...", "Search host / rule / node / process..."), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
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
                .frame(maxWidth: 280)

                Text(tr("活跃连接: \(filtered.count)", "Active: \(filtered.count)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Text(tr("提示：右键任意连接可一键加入直连或代理规则", "Tip: Right-click any connection to add a rule"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Button(role: .destructive) {
                    store.closeAllConnections()
                } label: {
                    Label(tr("断开全部", "Close All"), systemImage: "xmark.circle")
                }
                .controlSize(.small)
                .disabled(!store.isRunning || store.activeConnections.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if !store.isRunning {
                VStack(spacing: 8) {
                    Image(systemName: "network.slash")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(tr("代理内核未启动", "Proxy core is not running"))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(filtered, selection: $selectedConnID) {
                    TableColumn(tr("目标主机", "Host")) { c in
                        HStack(spacing: 6) {
                            Text(c.network)
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15))
                                .cornerRadius(3)
                            Text(c.host)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                        }
                    }
                    .width(min: 200, ideal: 260)

                    TableColumn(tr("命中规则", "Rule")) { c in
                        Text(c.rule.isEmpty ? "—" : c.rule)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .width(min: 120, ideal: 165)

                    TableColumn(tr("出口节点", "Node")) { c in
                        Text(c.chains.reversed().joined(separator: " → "))
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .width(min: 130, ideal: 185)

                    TableColumn(tr("流量 (↓ / ↑)", "Traffic")) { c in
                        Text("↓\(formatBytes(c.down)) / ↑\(formatBytes(c.up))")
                            .font(.system(.caption2, design: .monospaced))
                    }
                    .width(min: 115, ideal: 135)

                    TableColumn(tr("进程", "Process")) { c in
                        Text(c.process.isEmpty ? "—" : c.process)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .width(min: 70, ideal: 95)
                }
                .contextMenu(forSelectionType: String.self) { items in
                    if let id = items.first, let c = filtered.first(where: { $0.id == id }) {
                        Button(tr("将 \(c.host) 加入直连规则 (DIRECT)", "Add \(c.host) → DIRECT Rule")) {
                            store.quickAddRule(hostWithPort: c.host, action: "DIRECT")
                        }
                        if let grp = store.groups.first?.name {
                            Button(tr("将 \(c.host) 加入代理规则 (\(grp))", "Add \(c.host) → \(grp) Rule")) {
                                store.quickAddRule(hostWithPort: c.host, action: grp)
                            }
                        }
                        Button(tr("将 \(c.host) 加入拦截规则 (REJECT)", "Add \(c.host) → REJECT Rule")) {
                            store.quickAddRule(hostWithPort: c.host, action: "REJECT")
                        }
                        Divider()
                        Button(tr("断开此连接", "Close Connection"), role: .destructive) {
                            store.closeConnection(id: c.id)
                        }
                    }
                }
            }
        }
    }
}

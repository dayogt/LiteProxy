import SwiftUI

struct RulesView: View {
    @ObservedObject var store: ProxyStore

    @State private var newRuleType: RuleType = .domainSuffix
    @State private var newRuleValue: String = ""
    @State private var newRuleAction: String = "DIRECT"
    @State private var newBypassDomain: String = ""

    private var availableActions: [String] {
        var list = ["DIRECT", "REJECT"]
        for g in store.groups {
            if !list.contains(g.name) {
                list.append(g.name)
            }
        }
        return list
    }

    var body: some View {
        let _ = store.language
        VSplitView {
            // Top: User Override Rules (prepended to rules: in runtime.yaml)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("置顶自定义规则 (User Rules Override)", "Custom Override Rules"))
                            .font(.headline)
                        Text(tr("自动插入到当前配置 rules: 最顶部，切换配置或更新订阅不会丢失", "Prepended to rules: automatically — preserved across profile switches & subscription updates"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    Menu(tr("快捷模板", "Presets")) {
                        Button(tr("Tailscale 直连 (*.ts.net + 100.64.0.0/10)", "Tailscale Direct")) {
                            store.addUserRule(type: .domainSuffix, value: "ts.net", action: "DIRECT")
                            store.addUserRule(type: .ipCidr, value: "100.64.0.0/10", action: "DIRECT")
                        }
                        Button(tr("局域网直连 (192.168/16, 10/8)", "LAN Direct")) {
                            store.addUserRule(type: .ipCidr, value: "192.168.0.0/16", action: "DIRECT")
                            store.addUserRule(type: .ipCidr, value: "10.0.0.0/8", action: "DIRECT")
                        }
                        if let firstGroup = store.groups.first?.name {
                            Button(tr("AI 域名走 \(firstGroup)", "Route AI via \(firstGroup)")) {
                                store.addUserRule(type: .domainSuffix, value: "openai.com", action: firstGroup)
                                store.addUserRule(type: .domainSuffix, value: "chatgpt.com", action: firstGroup)
                                store.addUserRule(type: .domainSuffix, value: "claude.ai", action: firstGroup)
                                store.addUserRule(type: .domainSuffix, value: "gemini.google.com", action: firstGroup)
                            }
                        }
                    }
                    .controlSize(.small)

                    Button {
                        store.applyUserRules()
                    } label: {
                        Label(tr("应用并重载", "Apply & Reload"), systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                // Add rule bar
                HStack(spacing: 8) {
                    Picker("", selection: $newRuleType) {
                        ForEach(RuleType.allCases) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 145)

                    TextField(tr("域名 / 关键词 / CIDR / 进程名...", "Domain / keyword / CIDR / process..."), text: $newRuleValue)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addRule() }

                    Picker("", selection: $newRuleAction) {
                        ForEach(availableActions, id: \.self) { act in
                            Text(act).tag(act)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)

                    Button {
                        addRule()
                    } label: {
                        Label(tr("添加", "Add"), systemImage: "plus")
                    }
                    .controlSize(.small)
                    .disabled(newRuleValue.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

                Divider()

                if store.userRules.isEmpty {
                    VStack(spacing: 8) {
                        Text(tr("暂无置顶自定义规则", "No custom override rules yet"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(tr("可在上方添加规则，或在「连接」页右键任意连接一键加入规则", "Add rules above or right-click any live connection in Connections tab"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(Array(store.userRules.enumerated()), id: \.element.id) { idx, rule in
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { rule.enabled },
                                    set: { _ in store.toggleUserRule(rule.id) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)

                                Text(rule.type.rawValue)
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.14))
                                    .cornerRadius(4)
                                    .frame(width: 120, alignment: .leading)

                                Text(rule.value)
                                    .font(.system(.callout, design: .monospaced))
                                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                                    .lineLimit(1)

                                Spacer()

                                Text(rule.action)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(actionColor(rule.action).opacity(0.15))
                                    .foregroundStyle(actionColor(rule.action))
                                    .cornerRadius(4)

                                Button {
                                    store.moveUserRule(id: rule.id, offset: -1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == 0)

                                Button {
                                    store.moveUserRule(id: rule.id, offset: 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == store.userRules.count - 1)

                                Button(role: .destructive) {
                                    store.deleteUserRule(rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .frame(minHeight: 260)

            // Bottom: System Proxy Bypass Domains
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tr("系统代理绕过列表 (Bypass Domains)", "System Proxy Bypass Domains"))
                            .font(.subheadline.bold())
                        Text(tr("这些域名/网段将直接绕过 macOS 系统代理（默认跳过 Tailscale 与局域网）", "Domains/CIDRs that bypass macOS System Proxy (Tailscale & LAN skipped by default)"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(tr("恢复默认", "Reset Defaults")) {
                        store.resetBypassDomains()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    TextField(tr("添加绕过域名或网段（如 *.internal.net）", "Add bypass domain or CIDR (e.g. *.internal.net)"), text: $newBypassDomain)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addBypass() }
                    Button(tr("添加", "Add")) { addBypass() }
                        .controlSize(.small)
                        .disabled(newBypassDomain.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.bypassDomains, id: \.self) { domain in
                            HStack(spacing: 4) {
                                Text(domain)
                                    .font(.system(.caption, design: .monospaced))
                                Button {
                                    store.removeBypassDomain(domain)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.12))
                            .cornerRadius(6)
                        }
                    }
                }
            }
            .padding(14)
            .frame(minHeight: 130, maxHeight: 180)
        }
    }

    private func addRule() {
        let v = newRuleValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return }
        store.addUserRule(type: newRuleType, value: v, action: newRuleAction)
        newRuleValue = ""
    }

    private func addBypass() {
        let d = newBypassDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !d.isEmpty else { return }
        store.addBypassDomain(d)
        newBypassDomain = ""
    }

    private func actionColor(_ action: String) -> Color {
        switch action {
        case "DIRECT": return .green
        case "REJECT": return .red
        default: return .accentColor
        }
    }
}

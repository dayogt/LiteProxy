import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ProxyStore

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // General
                GroupBox(tr("常规设置", "General")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(tr("界面语言", "Language"))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.language },
                                set: { store.setLanguage($0) }
                            )) {
                                Text("中文").tag(AppLanguage.zh)
                                Text("English").tag(AppLanguage.en)
                                Text(tr("跟随系统", "System")).tag(AppLanguage.system)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                        }

                        HStack {
                            Text(tr("外观主题", "Appearance"))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.theme },
                                set: { store.setTheme($0) }
                            )) {
                                ForEach(AppTheme.allCases) { t in
                                    Text(t.label).tag(t)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                        }

                        Toggle(tr("登录 macOS 时自动启动 LiteProxy", "Launch LiteProxy at login"), isOn: Binding(
                            get: { store.launchAtLogin },
                            set: { store.toggleLaunchAtLogin($0) }
                        ))

                        Toggle(tr("在菜单栏图标旁显示实时下行网速", "Show live download speed in menu bar"), isOn: Binding(
                            get: { store.showSpeedInMenuBar },
                            set: { store.setShowSpeedInMenuBar($0) }
                        ))
                    }
                    .padding(6)
                }

                // Developer / Terminal helper
                GroupBox(tr("终端与工具", "Terminal & Tools")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tr("复制终端代理环境变量", "Copy Terminal Proxy Env"))
                                Text("export https_proxy=http://127.0.0.1:\(store.currentMixedPort) ...")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                store.copyTerminalProxyCommand()
                            } label: {
                                Label(tr("复制命令", "Copy"), systemImage: "doc.on.doc")
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(6)
                }

                // Kernel & Workspace
                GroupBox(tr("Mihomo 内核与目录", "Mihomo Core & Workspace")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(tr("内核版本", "Core Version"))
                            Spacer()
                            Text(store.mihomoVersion ?? tr("未启动", "Not running"))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Text(tr("当前内核路径", "Binary Path"))
                            Spacer()
                            Text(store.locateMihomoBinary(forTun: store.tunEnabled)?.path ?? tr("未找到", "Not found"))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        HStack {
                            Text(tr("TUN 提权状态", "TUN Authorization"))
                            Spacer()
                            Text(store.tunAuthorized ? tr("已授权", "Authorized") : tr("未授权", "Not Authorized"))
                                .font(.caption)
                                .foregroundStyle(store.tunAuthorized ? .green : .orange)
                            if !store.tunAuthorized {
                                Button(tr("立即授权", "Authorize")) {
                                    store.authorizeTunOnce()
                                }
                                .controlSize(.mini)
                            }
                        }
                        Divider()
                        HStack(spacing: 10) {
                            Button(tr("打开工作目录 (~/.liteproxy)", "Open Workspace")) {
                                NSWorkspace.shared.open(store.workDir)
                            }
                            .controlSize(.small)
                            Button(tr("打开配置目录", "Open Profiles")) {
                                store.openProfilesFolder()
                            }
                            .controlSize(.small)
                            Button(tr("查看运行日志", "View Logs")) {
                                store.openLogFile()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(6)
                }
            }
            .padding(18)
        }
    }
}

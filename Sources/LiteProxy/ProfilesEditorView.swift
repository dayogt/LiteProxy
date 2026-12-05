import AppKit
import SwiftUI

struct ProfilesEditorView: View {
    @ObservedObject var store: ProxyStore

    @State private var editingProfile: ProfileItem?
    @State private var editorText: String = ""
    @State private var isDirty = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    @State private var showSubSheet = false
    @State private var subName = ""
    @State private var subURL = ""
    @State private var subError: String?

    var body: some View {
        let _ = store.language
        HSplitView {
            // Left: Profiles & Subscriptions list
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(tr("配置文件列表", "Profiles"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        showSubSheet = true
                    } label: {
                        Label(tr("订阅", "URL"), systemImage: "link.badge.plus")
                    }
                    .controlSize(.small)

                    Button {
                        store.importProfile()
                    } label: {
                        Label(tr("导入", "File"), systemImage: "doc.badge.plus")
                    }
                    .controlSize(.small)
                }
                .padding(10)

                Divider()

                List(selection: Binding(
                    get: { editingProfile?.id },
                    set: { id in
                        if let id, let p = store.profiles.first(where: { $0.id == id }) {
                            loadForEditing(p)
                        }
                    }
                )) {
                    ForEach(store.profiles) { profile in
                        let meta = store.subscriptions[profile.filename]
                        let isActive = store.selectedProfile?.id == profile.id
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: isActive ? "checkmark.circle.fill" : "doc.text")
                                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                    .font(.caption)
                                Text(profile.name)
                                    .font(.callout)
                                    .fontWeight(isActive ? .semibold : .regular)
                                    .lineLimit(1)
                                Spacer()
                                if meta != nil {
                                    Text("SUB")
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.18))
                                        .foregroundStyle(Color.accentColor)
                                        .cornerRadius(3)
                                }
                            }

                            if let meta {
                                HStack(spacing: 6) {
                                    if let used = meta.usedBytes, let total = meta.total, total > 0 {
                                        Text("\(formatBytes(used)) / \(formatBytes(total))")
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    if let updated = meta.updatedAt {
                                        Text(updated, style: .relative)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(profile.id)
                        .contextMenu {
                            Button(tr("设为当前配置", "Use This Profile")) {
                                store.selectProfile(profile)
                            }
                            if store.subscriptions[profile.filename] != nil {
                                Button(tr("更新订阅", "Update Subscription")) {
                                    Task {
                                        let res = await store.updateSubscription(for: profile)
                                        if res.ok, editingProfile?.id == profile.id {
                                            loadForEditing(profile)
                                        }
                                        feedbackMessage = res.message
                                        feedbackIsError = !res.ok
                                    }
                                }
                            }
                            Button(tr("在 Finder 中显示", "Reveal in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([profile.url])
                            }
                            Divider()
                            Button(tr("删除配置", "Delete Profile"), role: .destructive) {
                                if editingProfile?.id == profile.id {
                                    editingProfile = nil
                                    editorText = ""
                                }
                                store.deleteProfile(profile)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            .frame(minWidth: 220, idealWidth: 250, maxWidth: 300)

            // Right: Built-in YAML Editor
            VStack(spacing: 0) {
                if let profile = editingProfile {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(profile.filename)
                                    .font(.headline)
                                if isDirty {
                                    Text(tr("未保存", "Modified"))
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.2))
                                        .foregroundStyle(.orange)
                                        .cornerRadius(4)
                                }
                            }
                            Text(profile.url.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        if store.subscriptions[profile.filename] != nil {
                            Button {
                                Task {
                                    let res = await store.updateSubscription(for: profile)
                                    if res.ok { loadForEditing(profile) }
                                    feedbackMessage = res.message
                                    feedbackIsError = !res.ok
                                }
                            } label: {
                                Label(tr("更新订阅", "Update"), systemImage: "arrow.triangle.2.circlepath")
                            }
                            .controlSize(.small)
                            .disabled(store.isUpdatingSubscription)
                        }

                        Button {
                            let res = store.validateYAMLText(editorText)
                            feedbackMessage = res.message
                            feedbackIsError = !res.ok
                        } label: {
                            Label(tr("校验语法", "Validate"), systemImage: "checkmark.shield")
                        }
                        .controlSize(.small)

                        Button {
                            Task {
                                let res = await store.saveProfileContent(profile, text: editorText)
                                feedbackMessage = res.message
                                feedbackIsError = !res.ok
                                if res.ok { isDirty = false }
                            }
                        } label: {
                            Label(tr("保存并应用", "Save & Apply"), systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    if let msg = feedbackMessage {
                        HStack(spacing: 6) {
                            Image(systemName: feedbackIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(feedbackIsError ? .red : .green)
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(feedbackIsError ? .red : .green)
                                .lineLimit(3)
                            Spacer()
                            Button(tr("关闭", "Dismiss")) { feedbackMessage = nil }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background((feedbackIsError ? Color.red : Color.green).opacity(0.08))
                    }

                    Divider()

                    TextEditor(text: Binding(
                        get: { editorText },
                        set: { newVal in
                            editorText = newVal
                            isDirty = true
                        }
                    ))
                    .font(.system(size: 12, design: .monospaced))
                    .padding(6)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text(tr("选择左侧配置文件以编辑 YAML", "Select a profile to edit YAML"))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if editingProfile == nil, let first = store.selectedProfile ?? store.profiles.first {
                loadForEditing(first)
            }
        }
        .sheet(isPresented: $showSubSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("导入远程订阅 (URL)", "Import Remote Subscription"))
                    .font(.headline)

                TextField(tr("配置名称（例如: MySub）", "Profile name (e.g. MySub)"), text: $subName)
                    .textFieldStyle(.roundedBorder)

                TextField("https://...", text: $subURL)
                    .textFieldStyle(.roundedBorder)

                if let subError {
                    Text(subError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack {
                    Spacer()
                    Button(tr("取消", "Cancel")) {
                        subError = nil
                        showSubSheet = false
                    }
                    Button(tr("下载并导入", "Download & Import")) {
                        Task {
                            subError = nil
                            let res = await store.importSubscription(name: subName, urlString: subURL)
                            if res.ok {
                                subName = ""
                                subURL = ""
                                showSubSheet = false
                                if let sel = store.selectedProfile {
                                    loadForEditing(sel)
                                }
                            } else {
                                subError = res.message
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(subURL.trimmingCharacters(in: .whitespaces).isEmpty || store.isUpdatingSubscription)
                }
            }
            .padding(18)
            .frame(width: 420)
        }
    }

    private func loadForEditing(_ profile: ProfileItem) {
        editingProfile = profile
        editorText = store.loadProfileText(profile)
        isDirty = false
        feedbackMessage = nil
    }
}

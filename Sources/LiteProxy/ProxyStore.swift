import AppKit
import Foundation
import ServiceManagement
import SwiftUI

struct ProfileItem: Identifiable, Hashable, Sendable {
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    var filename: String { url.lastPathComponent }
    var id: String { url.path }
}

@MainActor
final class ProxyStore: ObservableObject {
    @Published var language: AppLanguage = AppLanguage.current
    @Published var theme: AppTheme = AppTheme.current
    @Published var isRunning = false
    @Published var systemProxyEnabled = false
    @Published var tunEnabled = false
    @Published var tunAuthorized = false
    @Published var mode: ProxyMode = .rule
    @Published var profiles: [ProfileItem] = []
    @Published var selectedProfile: ProfileItem?
    @Published var groups: [ProxyGroupInfo] = []
    @Published var nodes: [NodeInfo] = []
    @Published var delays: [String: Int] = [:]
    @Published var testingNodes: Set<String> = []
    @Published var testedSpeeds: [String: Double] = [:]
    @Published var testingSpeedNode: String?
    @Published var isTestingSpeeds = false
    @Published var liveSpeeds: [String: TrafficStats] = [:]
    @Published var activeConnCounts: [String: Int] = [:]
    @Published var activeConnections: [ConnectionSample] = []
    @Published var traffic = TrafficStats()
    @Published var isTestingUnlock = false
    @Published var exitInfo: ExitInfo?
    @Published var unlockResults: [UnlockResult] = []
    @Published var statusMessage: String = tr("未启动", "Stopped")
    @Published var errorMessage: String?
    @Published var toastMessage: String?

    // User rules, bypass domains, subscriptions, settings
    @Published var userRules: [UserRule] = []
    @Published var bypassDomains: [String] = UserConfigStore.defaultBypassDomains
    @Published var subscriptions: [String: SubscriptionMeta] = [:]
    @Published var isUpdatingSubscription = false
    @Published var mihomoVersion: String?
    @Published var launchAtLogin = false
    @Published var showSpeedInMenuBar = false

    let workDir: URL
    let profilesDir: URL
    let binDir: URL
    let runtimeConfigURL: URL
    let logFileURL: URL
    let userRulesURL: URL
    let bypassDomainsURL: URL
    let subscriptionsURL: URL

    private let controllerPort = 19090
    private let apiSecret: String
    private var api: MihomoAPI
    private var process: Process?
    private var trafficTask: Task<Void, Never>?
    private var connectionsTask: Task<Void, Never>?
    private var speedTestTask: Task<Void, Never>?
    private(set) var currentMixedPort = 7897
    private var nodeProviderMap: [String: String] = [:]
    private var globalAllNodes: Set<String> = []

    private enum PrefKey {
        static let selectedProfile = "liteproxy.selectedProfile"
        static let mode = "liteproxy.mode"
        static let showSpeedInMenuBar = "liteproxy.showSpeedInMenuBar"
    }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.workDir = home.appendingPathComponent(".liteproxy", isDirectory: true)
        self.profilesDir = workDir.appendingPathComponent("profiles", isDirectory: true)
        self.binDir = workDir.appendingPathComponent("bin", isDirectory: true)
        self.runtimeConfigURL = workDir.appendingPathComponent("runtime.yaml")
        self.logFileURL = workDir.appendingPathComponent("mihomo.log")
        self.userRulesURL = workDir.appendingPathComponent("user-rules.json")
        self.bypassDomainsURL = workDir.appendingPathComponent("bypass-domains.json")
        self.subscriptionsURL = workDir.appendingPathComponent("subscriptions.json")
        self.apiSecret = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        self.api = MihomoAPI(port: controllerPort, secret: apiSecret)

        bootstrapWorkspace()
        loadPersistedState()
        refreshProfiles()
        checkTunAuthorization()
        refreshLaunchAtLoginStatus()

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stop()
            }
        }
    }

    private func loadPersistedState() {
        let ud = UserDefaults.standard
        if let rawMode = ud.string(forKey: PrefKey.mode), let m = ProxyMode(rawValue: rawMode) {
            self.mode = m
        }
        self.showSpeedInMenuBar = ud.bool(forKey: PrefKey.showSpeedInMenuBar)
        self.userRules = UserConfigStore.loadRules(from: userRulesURL)
        self.bypassDomains = UserConfigStore.loadBypassDomains(from: bypassDomainsURL)
        self.subscriptions = UserConfigStore.loadSubscriptions(from: subscriptionsURL)
        self.theme.applyToApp()
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    func setLanguage(_ lang: AppLanguage) {
        UserDefaults.standard.set(lang.rawValue, forKey: AppLanguage.defaultsKey)
        language = lang
        updateRunningStatus()
        objectWillChange.send()
    }

    func setTheme(_ newTheme: AppTheme) {
        UserDefaults.standard.set(newTheme.rawValue, forKey: AppTheme.defaultsKey)
        theme = newTheme
        newTheme.applyToApp()
    }

    func setShowSpeedInMenuBar(_ show: Bool) {
        showSpeedInMenuBar = show
        UserDefaults.standard.set(show, forKey: PrefKey.showSpeedInMenuBar)
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
            showToast(enabled ? tr("已开启开机自启", "Launch at login enabled") : tr("已关闭开机自启", "Launch at login disabled"))
        } catch {
            refreshLaunchAtLoginStatus()
            errorMessage = tr("设置开机自启失败: \(error.localizedDescription)", "Launch at login failed: \(error.localizedDescription)")
        }
    }

    func copyTerminalProxyCommand() {
        let p = currentMixedPort
        let cmd = "export https_proxy=http://127.0.0.1:\(p) http_proxy=http://127.0.0.1:\(p) all_proxy=socks5://127.0.0.1:\(p)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        showToast(tr("已复制终端代理命令 (端口 \(p))", "Copied proxy env (port \(p))"))
    }

    private func updateRunningStatus() {
        if isRunning {
            if tunEnabled && systemProxyEnabled {
                statusMessage = tr("运行中 (TUN + 系统代理)", "Running (TUN + System Proxy)")
            } else if tunEnabled {
                statusMessage = tr("运行中 (TUN)", "Running (TUN)")
            } else if systemProxyEnabled {
                statusMessage = tr("运行中 (系统代理)", "Running (System Proxy)")
            } else {
                statusMessage = tr("内核运行中", "Core Running")
            }
        } else {
            statusMessage = tr("未启动", "Stopped")
        }
    }

    private func bootstrapWorkspace() {
        let fm = FileManager.default
        try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        // Reuse existing GeoIP / MMDB files from Clash Verge if present to avoid slow downloads
        let cvDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev")
        for geoFile in ["Country.mmdb", "geoip.dat", "geosite.dat", "ASN.mmdb"] {
            let src = cvDir.appendingPathComponent(geoFile)
            let dst = workDir.appendingPathComponent(geoFile)
            if fm.fileExists(atPath: src.path) && !fm.fileExists(atPath: dst.path) {
                try? fm.createSymbolicLink(at: dst, withDestinationURL: src)
            }
        }
    }

    func refreshProfiles() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: profilesDir, includingPropertiesForKeys: nil)) ?? []
        let list = urls
            .filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .map { ProfileItem(url: $0) }
        self.profiles = list

        if let current = selectedProfile, list.contains(where: { $0.id == current.id }) {
            return
        }
        if let savedName = UserDefaults.standard.string(forKey: PrefKey.selectedProfile),
           let match = list.first(where: { $0.filename == savedName }) {
            self.selectedProfile = match
        } else {
            self.selectedProfile = list.first
        }
    }

    // MARK: - Mihomo Binary & TUN Auth

    private func isSetuidRoot(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let ownerID = attrs[.ownerAccountID] as? NSNumber,
              let perms = attrs[.posixPermissions] as? NSNumber else {
            return false
        }
        return ownerID.intValue == 0 && (perms.intValue & 0o4000) != 0
    }

    func locateMihomoBinary(forTun: Bool = false) -> URL? {
        let fm = FileManager.default
        let tunCandidates = [
            binDir.appendingPathComponent("mihomo-tun"),
            binDir.appendingPathComponent("mihomo")
        ]
        if forTun {
            if let priv = tunCandidates.first(where: { fm.isExecutableFile(atPath: $0.path) && isSetuidRoot($0) }) {
                return priv
            }
        }

        let userCandidates = [
            binDir.appendingPathComponent("mihomo-user"),
            binDir.appendingPathComponent("mihomo"),
            Bundle.main.resourceURL?.appendingPathComponent("mihomo"),
            URL(fileURLWithPath: "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo"),
            URL(fileURLWithPath: "/usr/local/bin/mihomo"),
            URL(fileURLWithPath: "/opt/homebrew/bin/mihomo")
        ].compactMap { $0 }

        if !forTun,
           let nonRoot = userCandidates.first(where: { fm.isExecutableFile(atPath: $0.path) && !isSetuidRoot($0) }) {
            return nonRoot
        }
        return userCandidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    func checkTunAuthorization() {
        let tunBin = binDir.appendingPathComponent("mihomo-tun")
        let legacyBin = binDir.appendingPathComponent("mihomo")
        self.tunAuthorized = isSetuidRoot(tunBin) || isSetuidRoot(legacyBin)
    }

    func authorizeTunOnce() {
        guard let sourceBin = locateMihomoBinary(forTun: false) ?? locateMihomoBinary(forTun: true) else {
            errorMessage = tr("未找到 mihomo 内核文件", "mihomo binary not found")
            return
        }
        let dst = binDir.appendingPathComponent("mihomo-tun").path
        let src = sourceBin.path
        let cmd = "cp '\(src)' '\(dst)' && chown root:wheel '\(dst)' && chmod 4755 '\(dst)'"
        let appleScript = "do shell script \"\(cmd)\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript]
        do {
            try proc.run()
            proc.waitUntilExit()
            checkTunAuthorization()
            if tunAuthorized {
                errorMessage = nil
                statusMessage = tr("TUN 权限已授权", "TUN authorized")
            } else {
                errorMessage = tr("TUN 授权未完成", "TUN authorization cancelled")
            }
        } catch {
            errorMessage = tr("授权失败: \(error.localizedDescription)", "Authorization failed: \(error.localizedDescription)")
        }
    }

    private func hasRunningLiteProxyMihomo() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "/.liteproxy/runtime.yaml"]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func killStaleMihomoIfNeeded() {
        guard hasRunningLiteProxyMihomo() else { return }

        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "/.liteproxy/runtime.yaml"]
        try? pkill.run()
        pkill.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.25)

        if hasRunningLiteProxyMihomo() {
            let script = "do shell script \"pkill -f /.liteproxy/runtime.yaml || true\" with administrator privileges"
            let osa = Process()
            osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            osa.arguments = ["-e", script]
            try? osa.run()
            osa.waitUntilExit()
            Thread.sleep(forTimeInterval: 0.35)
        }
    }

    // MARK: - Runtime Config Generation (with User Override Rules)

    private func buildRuntimeConfig(from profile: ProfileItem) throws -> Int {
        var text = try String(contentsOf: profile.url, encoding: .utf8)

        // Extract mixed-port (default 7897)
        var detectedPort = 7897
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("mixed-port:") {
                let val = trimmed.replacingOccurrences(of: "mixed-port:", with: "").trimmingCharacters(in: .whitespaces)
                if let p = Int(val) { detectedPort = p }
            }
        }

        // Remove any existing external-controller / secret lines so our controller is authoritative
        let filteredLines = text.components(separatedBy: .newlines).filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.hasPrefix("external-controller:") && !t.hasPrefix("secret:")
        }
        text = filteredLines.joined(separator: "\n")

        // Replace any existing top-level `tun:` block with one driven by the UI toggle
        var kept: [String] = []
        var inTun = false
        for line in text.components(separatedBy: .newlines) {
            let isTopLevel = !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("\t") && !line.hasPrefix("#")
            if isTopLevel {
                inTun = line.hasPrefix("tun:")
                if inTun { continue }
            } else if inTun {
                continue
            }
            kept.append(line)
        }
        text = kept.joined(separator: "\n")
        if tunEnabled {
            text += """

            tun:
              enable: true
              stack: system
              dns-hijack: ["any:53", "tcp://any:53"]
              auto-route: true
              auto-redirect: false
              auto-detect-interface: true
              strict-route: false
              route-exclude-address:
                - 100.64.0.0/10

            """
        } else {
            text += "\ntun:\n  enable: false\n"
        }

        // Inject enabled user override rules at the top of `rules:`
        let enabledRules = userRules.filter { $0.enabled && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
        if !enabledRules.isEmpty {
            let injectedBlock = enabledRules.map { $0.yamlLine }.joined(separator: "\n")
            if let rulesRange = text.range(of: #"(?m)^rules:[ \t]*$"#, options: .regularExpression) {
                text.insert(contentsOf: "\n" + injectedBlock, at: rulesRange.upperBound)
            } else {
                text += "\nrules:\n\(injectedBlock)\n"
            }
        }

        // Force mode
        if let modeRange = text.range(of: #"(?m)^mode:[ \t]*\w+"#, options: .regularExpression) {
            text.replaceSubrange(modeRange, with: "mode: \(mode.rawValue)")
        } else {
            text = "mode: \(mode.rawValue)\n" + text
        }

        // Prepend our local REST controller
        let header = """
        external-controller: 127.0.0.1:\(controllerPort)
        secret: "\(apiSecret)"

        """
        let finalYAML = header + text
        try finalYAML.write(to: runtimeConfigURL, atomically: true, encoding: .utf8)
        return detectedPort
    }

    // MARK: - Core Lifecycle

    func start() async {
        guard let profile = selectedProfile else {
            errorMessage = tr("请先导入一个 YAML 配置文件", "Please import a YAML profile first")
            return
        }
        if tunEnabled && !tunAuthorized {
            authorizeTunOnce()
            if !tunAuthorized {
                tunEnabled = false
                return
            }
        }
        guard let binURL = locateMihomoBinary(forTun: tunEnabled) else {
            errorMessage = tr(
                "未找到 mihomo 内核（请放置到 ~/.liteproxy/bin/mihomo）",
                "mihomo binary not found (place at ~/.liteproxy/bin/mihomo)"
            )
            return
        }

        stopCoreOnly()
        killStaleMihomoIfNeeded()
        errorMessage = nil
        statusMessage = tr("正在启动内核...", "Starting core...")

        do {
            currentMixedPort = try buildRuntimeConfig(from: profile)
        } catch {
            errorMessage = tr("生成配置失败: \(error.localizedDescription)", "Config generation failed: \(error.localizedDescription)")
            statusMessage = tr("启动失败", "Start failed")
            return
        }

        FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
        let logHandle = try? FileHandle(forWritingTo: logFileURL)

        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = ["-d", workDir.path, "-f", runtimeConfigURL.path]
        proc.standardOutput = logHandle
        proc.standardError = logHandle

        do {
            try proc.run()
            self.process = proc
        } catch {
            errorMessage = tr("启动 mihomo 失败: \(error.localizedDescription)", "Failed to launch mihomo: \(error.localizedDescription)")
            statusMessage = tr("启动失败", "Start failed")
            return
        }

        var ready = false
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(200))
            if await api.checkHealth() {
                ready = true
                break
            }
            if !proc.isRunning { break }
        }

        if ready {
            self.isRunning = true
            self.delays = [:]
            self.testedSpeeds = [:]
            self.mihomoVersion = await api.fetchVersion()
            updateRunningStatus()
            if systemProxyEnabled {
                SystemProxyManager.enable(port: currentMixedPort, bypassDomains: bypassDomains)
            }
            await refreshAll()
            if nodes.isEmpty {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if self.isRunning { await self.refreshAll() }
                }
            }
            startTrafficStream()
            startConnectionsPolling()
        } else {
            stopCoreOnly()
            errorMessage = tr("内核启动超时，请点击“查看日志”排查", "Core start timed out — check logs for details")
            statusMessage = tr("启动失败", "Start failed")
        }
    }

    func stop() {
        stopCoreOnly()
        if systemProxyEnabled {
            SystemProxyManager.disable()
            systemProxyEnabled = false
        }
        isRunning = false
        groups = []
        nodes = []
        liveSpeeds = [:]
        activeConnCounts = [:]
        activeConnections = []
        traffic = TrafficStats()
        statusMessage = tr("已停止", "Stopped")
    }

    private func stopCoreOnly() {
        speedTestTask?.cancel()
        speedTestTask = nil
        isTestingSpeeds = false
        testingSpeedNode = nil
        trafficTask?.cancel()
        trafficTask = nil
        connectionsTask?.cancel()
        connectionsTask = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
            for _ in 0..<8 {
                if !proc.isRunning { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                killStaleMihomoIfNeeded()
            }
        }
        process = nil
    }

    func toggleRunning() {
        Task {
            if isRunning {
                stop()
            } else {
                await start()
            }
        }
    }

    func toggleSystemProxy(_ enabled: Bool) {
        systemProxyEnabled = enabled
        if enabled {
            if isRunning {
                SystemProxyManager.enable(port: currentMixedPort, bypassDomains: bypassDomains)
                updateRunningStatus()
            } else {
                Task { await start() }
            }
        } else {
            SystemProxyManager.disable()
            updateRunningStatus()
        }
    }

    func toggleTun(_ enabled: Bool) {
        if enabled && !tunAuthorized {
            authorizeTunOnce()
            if !tunAuthorized {
                tunEnabled = false
                return
            }
        }
        tunEnabled = enabled
        if isRunning {
            Task { await start() }
        }
    }

    func selectProfile(_ profile: ProfileItem) {
        selectedProfile = profile
        UserDefaults.standard.set(profile.filename, forKey: PrefKey.selectedProfile)
        if isRunning {
            Task { await start() }
        }
    }

    func updateMode(_ newMode: ProxyMode) {
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: PrefKey.mode)
        if isRunning {
            Task {
                try? await api.setMode(newMode)
            }
        }
    }

    // MARK: - Profile Editor, Validation & Subscriptions

    func loadProfileText(_ profile: ProfileItem) -> String {
        (try? String(contentsOf: profile.url, encoding: .utf8)) ?? ""
    }

    func validateYAMLText(_ text: String) -> (ok: Bool, message: String) {
        guard let binURL = locateMihomoBinary(forTun: false) ?? locateMihomoBinary(forTun: true) else {
            return (true, tr("未找到 mihomo 内核，已跳过校验", "mihomo not found; validation skipped"))
        }
        let tmpURL = workDir.appendingPathComponent(".validate-\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        do {
            try text.write(to: tmpURL, atomically: true, encoding: .utf8)
        } catch {
            return (false, error.localizedDescription)
        }

        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = ["-t", "-d", workDir.path, "-f", tmpURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if proc.terminationStatus == 0 {
                return (true, tr("校验通过", "Validation passed"))
            }
            let errLine = out.components(separatedBy: .newlines).last(where: { !$0.isEmpty }) ?? out
            return (false, errLine)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func saveProfileContent(_ profile: ProfileItem, text: String) async -> (ok: Bool, message: String) {
        let check = validateYAMLText(text)
        guard check.ok else {
            return check
        }
        do {
            try text.write(to: profile.url, atomically: true, encoding: .utf8)
            if isRunning && selectedProfile?.id == profile.id {
                await start()
            }
            showToast(tr("配置已保存并校验通过", "Profile saved & validated"))
            return (true, tr("已保存", "Saved"))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func importSubscription(name: String, urlString: String) async -> (ok: Bool, message: String) {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return (false, tr("请输入有效的 http/https 订阅链接", "Please enter a valid http/https URL"))
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".yaml", with: "")
            .replacingOccurrences(of: ".yml", with: "")
        let fileName = (cleanName.isEmpty ? "subscription-\(Int(Date().timeIntervalSince1970))" : cleanName) + ".yaml"

        isUpdatingSubscription = true
        defer { isUpdatingSubscription = false }

        guard let (text, userinfoHeader) = await fetchSubscriptionContent(url: url) else {
            return (false, tr("下载订阅失败，请检查链接或网络", "Failed to download subscription"))
        }
        let check = validateYAMLText(text)
        guard check.ok else {
            return (false, tr("订阅内容校验失败: \(check.message)", "Invalid YAML: \(check.message)"))
        }

        let dstURL = profilesDir.appendingPathComponent(fileName)
        do {
            try text.write(to: dstURL, atomically: true, encoding: .utf8)
            let parsed = UserConfigStore.parseSubscriptionUserinfo(userinfoHeader)
            subscriptions[fileName] = SubscriptionMeta(
                url: trimmedURL,
                updatedAt: Date(),
                upload: parsed.upload,
                download: parsed.download,
                total: parsed.total,
                expire: parsed.expire
            )
            UserConfigStore.saveSubscriptions(subscriptions, to: subscriptionsURL)
            refreshProfiles()
            if let item = profiles.first(where: { $0.filename == fileName }) {
                selectProfile(item)
            }
            showToast(tr("订阅导入成功", "Subscription imported"))
            return (true, tr("导入成功", "Imported"))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func updateSubscription(for profile: ProfileItem) async -> (ok: Bool, message: String) {
        guard let meta = subscriptions[profile.filename], let url = URL(string: meta.url) else {
            return (false, tr("该配置不是远程订阅", "Not a remote subscription"))
        }
        isUpdatingSubscription = true
        defer { isUpdatingSubscription = false }

        guard let (text, userinfoHeader) = await fetchSubscriptionContent(url: url) else {
            return (false, tr("更新订阅失败", "Subscription update failed"))
        }
        let check = validateYAMLText(text)
        guard check.ok else {
            return (false, tr("订阅内容校验失败: \(check.message)", "Invalid YAML: \(check.message)"))
        }
        do {
            try text.write(to: profile.url, atomically: true, encoding: .utf8)
            let parsed = UserConfigStore.parseSubscriptionUserinfo(userinfoHeader)
            var updated = meta
            updated.updatedAt = Date()
            if parsed.upload != nil { updated.upload = parsed.upload }
            if parsed.download != nil { updated.download = parsed.download }
            if parsed.total != nil { updated.total = parsed.total }
            if parsed.expire != nil { updated.expire = parsed.expire }
            subscriptions[profile.filename] = updated
            UserConfigStore.saveSubscriptions(subscriptions, to: subscriptionsURL)
            if isRunning && selectedProfile?.id == profile.id {
                await start()
            }
            showToast(tr("订阅已更新", "Subscription updated"))
            return (true, tr("更新成功", "Updated"))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func fetchSubscriptionContent(url: URL) async -> (String, String?)? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("clash-verge/v2.0.0", forHTTPHeaderField: "User-Agent")

        // Try direct first, then fallback through local proxy if running
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return (text, http.value(forHTTPHeaderField: "Subscription-Userinfo"))
        }

        if isRunning {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: currentMixedPort,
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: currentMixedPort
            ]
            let session = URLSession(configuration: cfg)
            defer { session.invalidateAndCancel() }
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let text = String(data: data, encoding: .utf8), !text.isEmpty {
                return (text, http.value(forHTTPHeaderField: "Subscription-Userinfo"))
            }
        }
        return nil
    }

    func deleteProfile(_ profile: ProfileItem) {
        try? FileManager.default.removeItem(at: profile.url)
        subscriptions.removeValue(forKey: profile.filename)
        UserConfigStore.saveSubscriptions(subscriptions, to: subscriptionsURL)
        let wasSelected = (selectedProfile?.id == profile.id)
        refreshProfiles()
        if wasSelected && isRunning {
            if selectedProfile != nil {
                Task { await start() }
            } else {
                stop()
            }
        }
        showToast(tr("已删除配置 \(profile.name)", "Deleted \(profile.name)"))
    }

    // MARK: - User Override Rules & Bypass Domains

    func addUserRule(type: RuleType, value: String, action: String) {
        let cleanVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanVal.isEmpty else { return }
        let rule = UserRule(enabled: true, type: type, value: cleanVal, action: action)
        userRules.insert(rule, at: 0)
        UserConfigStore.saveRules(userRules, to: userRulesURL)
        showToast(tr("已添加规则（点击应用生效）", "Rule added (click Apply)"))
    }

    func toggleUserRule(_ id: UUID) {
        guard let idx = userRules.firstIndex(where: { $0.id == id }) else { return }
        userRules[idx].enabled.toggle()
        UserConfigStore.saveRules(userRules, to: userRulesURL)
    }

    func deleteUserRule(_ id: UUID) {
        userRules.removeAll { $0.id == id }
        UserConfigStore.saveRules(userRules, to: userRulesURL)
    }

    func moveUserRule(id: UUID, offset: Int) {
        guard let idx = userRules.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + offset
        guard target >= 0 && target < userRules.count else { return }
        let item = userRules.remove(at: idx)
        userRules.insert(item, at: target)
        UserConfigStore.saveRules(userRules, to: userRulesURL)
    }

    func applyUserRules() {
        UserConfigStore.saveRules(userRules, to: userRulesURL)
        if isRunning {
            Task {
                await start()
                showToast(tr("规则已应用并重载内核", "Rules applied & core reloaded"))
            }
        } else {
            showToast(tr("规则已保存", "Rules saved"))
        }
    }

    func quickAddRule(hostWithPort: String, action: String) {
        let host = hostWithPort.components(separatedBy: ":").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !host.isEmpty, host != "-" else { return }
        let isIP = host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
        let ruleType: RuleType = isIP ? .ipCidr : .domainSuffix
        let val = isIP ? "\(host)/32" : host

        if !userRules.contains(where: { $0.type == ruleType && $0.value.caseInsensitiveCompare(val) == .orderedSame }) {
            userRules.insert(UserRule(enabled: true, type: ruleType, value: val, action: action), at: 0)
            UserConfigStore.saveRules(userRules, to: userRulesURL)
        }
        if isRunning {
            Task {
                await start()
                showToast(tr("已添加规则: \(val) → \(action)", "Added rule: \(val) → \(action)"))
            }
        }
    }

    func addBypassDomain(_ domain: String) {
        let clean = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !bypassDomains.contains(clean) else { return }
        bypassDomains.append(clean)
        UserConfigStore.saveBypassDomains(bypassDomains, to: bypassDomainsURL)
        if isRunning && systemProxyEnabled {
            SystemProxyManager.enable(port: currentMixedPort, bypassDomains: bypassDomains)
        }
    }

    func removeBypassDomain(_ domain: String) {
        bypassDomains.removeAll { $0 == domain }
        UserConfigStore.saveBypassDomains(bypassDomains, to: bypassDomainsURL)
        if isRunning && systemProxyEnabled {
            SystemProxyManager.enable(port: currentMixedPort, bypassDomains: bypassDomains)
        }
    }

    func resetBypassDomains() {
        bypassDomains = UserConfigStore.defaultBypassDomains
        UserConfigStore.saveBypassDomains(bypassDomains, to: bypassDomainsURL)
        if isRunning && systemProxyEnabled {
            SystemProxyManager.enable(port: currentMixedPort, bypassDomains: bypassDomains)
        }
        showToast(tr("已恢复默认绕过列表", "Reset bypass domains to defaults"))
    }

    // MARK: - Nodes, Delays, Speed Tests & Connections

    func refreshAll() async {
        refreshProfiles()
        guard isRunning else { return }
        if let (fetchedGroups, fetchedNodes, globalAll) = try? await api.fetchAll() {
            self.groups = fetchedGroups
            self.nodes = fetchedNodes
            self.globalAllNodes = globalAll
            var provMap: [String: String] = [:]
            for node in fetchedNodes {
                if let p = node.providerName {
                    provMap[node.name] = p
                }
                if self.delays[node.name] == nil, let h = node.historyDelay, h > 0 {
                    self.delays[node.name] = h
                }
            }
            self.nodeProviderMap = provMap
        }
    }

    func refreshGroups() async {
        await refreshAll()
    }

    func selectNode(group: String, node: String) {
        Task {
            _ = await api.selectNode(group: group, node: node)
            await refreshAll()
        }
    }

    func testDelay(for node: String) {
        guard isRunning else { return }
        let provider = nodeProviderMap[node]
        testingNodes.insert(node)
        Task {
            let ms = await api.testDelay(node: node, providerName: provider)
            self.testingNodes.remove(node)
            self.delays[node] = ms ?? -1
        }
    }

    func testDelays(for nodeNames: [String]) {
        guard isRunning else { return }
        let unique = Array(Set(nodeNames)).filter { $0 != "DIRECT" && $0 != "REJECT" }
        for node in unique {
            testDelay(for: node)
        }
    }

    func testAllDelays() {
        let allNodes = nodes.isEmpty
            ? Array(Set(groups.flatMap { $0.all }))
            : nodes.map { $0.name }
        testDelays(for: allNodes)
    }

    func testSpeed(for node: String) {
        testSpeeds(for: [node])
    }

    func testSpeeds(for nodeNames: [String]) {
        guard isRunning, !nodeNames.isEmpty else { return }
        cancelSpeedTest()
        let targets = nodeNames.filter { $0 != "DIRECT" && $0 != "REJECT" }
        guard !targets.isEmpty else { return }

        isTestingSpeeds = true
        let port = currentMixedPort
        let origMode = mode

        speedTestTask = Task {
            let origGlobal = await api.fetchNow(group: "GLOBAL")
            var savedGroupSelections: [String: String] = [:]
            defer {
                let toRestore = savedGroupSelections
                Task { @MainActor in
                    for (grp, prevNow) in toRestore {
                        _ = await api.selectNode(group: grp, node: prevNow)
                    }
                    if let origGlobal {
                        _ = await api.selectNode(group: "GLOBAL", node: origGlobal)
                    }
                    try? await api.setMode(origMode)
                    self.testingSpeedNode = nil
                    self.isTestingSpeeds = false
                    await self.refreshAll()
                }
            }

            try? await api.setMode(.global)
            for node in targets {
                if Task.isCancelled { break }
                self.testingSpeedNode = node
                var switched = false
                if self.globalAllNodes.contains(node) {
                    switched = await api.selectNode(group: "GLOBAL", node: node)
                } else if let selector = self.groups.first(where: { $0.type == "Selector" && $0.all.contains(node) }) {
                    if savedGroupSelections[selector.name] == nil {
                        savedGroupSelections[selector.name] = await api.fetchNow(group: selector.name) ?? selector.now
                    }
                    let ok1 = await api.selectNode(group: "GLOBAL", node: selector.name)
                    let ok2 = await api.selectNode(group: selector.name, node: node)
                    switched = ok1 && ok2
                }
                guard switched else {
                    self.testedSpeeds[node] = -1
                    continue
                }
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { break }
                let bps = await SpeedProbe.measure(port: port, seconds: 4)
                if Task.isCancelled { break }
                self.testedSpeeds[node] = bps ?? -1
            }
        }
    }

    func cancelSpeedTest() {
        speedTestTask?.cancel()
        speedTestTask = nil
        testingSpeedNode = nil
        isTestingSpeeds = false
    }

    func closeConnection(id: String) {
        Task {
            await api.closeConnection(id: id)
            activeConnections.removeAll { $0.id == id }
        }
    }

    func closeAllConnections() {
        Task {
            await api.closeAllConnections()
            activeConnections = []
            showToast(tr("已断开全部连接", "Closed all connections"))
        }
    }

    func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.yaml]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = tr("导入配置", "Import Profile")
        if panel.runModal() == .OK, let srcURL = panel.url {
            let dstURL = profilesDir.appendingPathComponent(srcURL.lastPathComponent)
            try? FileManager.default.removeItem(at: dstURL)
            do {
                try FileManager.default.copyItem(at: srcURL, to: dstURL)
                refreshProfiles()
                if let imported = profiles.first(where: { $0.url == dstURL }) {
                    selectProfile(imported)
                }
            } catch {
                errorMessage = tr("导入失败: \(error.localizedDescription)", "Import failed: \(error.localizedDescription)")
            }
        }
    }

    func openProfilesFolder() {
        NSWorkspace.shared.open(profilesDir)
    }

    func openLogFile() {
        NSWorkspace.shared.open(logFileURL)
    }

    func runUnlockTest() {
        guard isRunning else {
            errorMessage = tr("请先开启代理内核后再测解锁", "Start proxy core before running unlock test")
            return
        }
        guard !isTestingUnlock else { return }
        isTestingUnlock = true
        errorMessage = nil
        let port = currentMixedPort
        Task {
            let (exit, results) = await UnlockTester.runAll(proxyPort: port)
            self.exitInfo = exit
            self.unlockResults = results
            self.isTestingUnlock = false
        }
    }

    // MARK: - Live Streams

    private func startTrafficStream() {
        trafficTask?.cancel()
        let baseURL = api.baseURL
        let secret = api.secret
        trafficTask = Task {
            var req = URLRequest(url: baseURL.appendingPathComponent("traffic"))
            if !secret.isEmpty {
                req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            }
            do {
                let (bytes, _) = try await URLSession.shared.bytes(for: req)
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    guard let data = line.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let up = json["up"] as? Int64,
                          let down = json["down"] as? Int64 else {
                        continue
                    }
                    self.traffic = TrafficStats(up: up, down: down)
                }
            } catch {
                // Stream closed on stop
            }
        }
    }

    private func startConnectionsPolling() {
        connectionsTask?.cancel()
        connectionsTask = Task {
            var prev: [String: (up: Int64, down: Int64)] = [:]
            var prevTime = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                if Task.isCancelled { break }
                guard let samples = try? await api.fetchConnections() else { continue }
                let now = Date()
                let dt = max(now.timeIntervalSince(prevTime), 0.5)
                var nextPrev: [String: (up: Int64, down: Int64)] = [:]
                var speeds: [String: TrafficStats] = [:]
                var counts: [String: Int] = [:]

                for s in samples {
                    nextPrev[s.id] = (s.up, s.down)
                    counts[s.node, default: 0] += 1
                    let dUp: Int64
                    let dDown: Int64
                    if let old = prev[s.id] {
                        dUp = max(0, s.up - old.up)
                        dDown = max(0, s.down - old.down)
                    } else {
                        dUp = 0
                        dDown = 0
                    }
                    var st = speeds[s.node] ?? TrafficStats()
                    st.up += Int64(Double(dUp) / dt)
                    st.down += Int64(Double(dDown) / dt)
                    speeds[s.node] = st
                }
                prev = nextPrev
                prevTime = now
                self.liveSpeeds = speeds
                self.activeConnCounts = counts
                self.activeConnections = samples.sorted { ($0.down + $0.up) > ($1.down + $1.up) }
            }
        }
    }
}

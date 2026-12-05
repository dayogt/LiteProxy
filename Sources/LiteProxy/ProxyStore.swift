import AppKit
import Foundation
import SwiftUI

struct ProfileItem: Identifiable, Hashable, Sendable {
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    var id: String { url.path }
}

@MainActor
final class ProxyStore: ObservableObject {
    @Published var language: AppLanguage = AppLanguage.current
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
    @Published var traffic = TrafficStats()
    @Published var isTestingUnlock = false
    @Published var exitInfo: ExitInfo?
    @Published var unlockResults: [UnlockResult] = []
    @Published var statusMessage: String = tr("未启动", "Stopped")
    @Published var errorMessage: String?

    let workDir: URL
    let profilesDir: URL
    let binDir: URL
    let runtimeConfigURL: URL
    let logFileURL: URL

    private let controllerPort = 19090
    private let apiSecret: String
    private var api: MihomoAPI
    private var process: Process?
    private var trafficTask: Task<Void, Never>?
    private var connectionsTask: Task<Void, Never>?
    private var speedTestTask: Task<Void, Never>?
    private var currentMixedPort = 7897
    private var nodeProviderMap: [String: String] = [:]
    private var globalAllNodes: Set<String> = []

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.workDir = home.appendingPathComponent(".liteproxy", isDirectory: true)
        self.profilesDir = workDir.appendingPathComponent("profiles", isDirectory: true)
        self.binDir = workDir.appendingPathComponent("bin", isDirectory: true)
        self.runtimeConfigURL = workDir.appendingPathComponent("runtime.yaml")
        self.logFileURL = workDir.appendingPathComponent("mihomo.log")
        self.apiSecret = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        self.api = MihomoAPI(port: controllerPort, secret: apiSecret)

        bootstrapWorkspace()
        refreshProfiles()
        checkTunAuthorization()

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

    func setLanguage(_ lang: AppLanguage) {
        UserDefaults.standard.set(lang.rawValue, forKey: AppLanguage.defaultsKey)
        language = lang
        updateRunningStatus()
        objectWillChange.send()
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
        if selectedProfile == nil || !list.contains(where: { $0.id == selectedProfile?.id }) {
            self.selectedProfile = list.first
        }
    }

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

        // Prefer a non-setuid binary when TUN is off so normal SIGTERM stops it cleanly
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

        // First try user-level pkill (no password needed for non-TUN instances)
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "/.liteproxy/runtime.yaml"]
        try? pkill.run()
        pkill.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.25)

        // If still alive, it's a root-owned setuid (TUN) orphan — stop with admin privileges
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

        // Wait up to 4 seconds for controller readiness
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
            updateRunningStatus()
            if systemProxyEnabled {
                SystemProxyManager.enable(port: currentMixedPort)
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
                SystemProxyManager.enable(port: currentMixedPort)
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
        if isRunning {
            Task { await start() }
        }
    }

    func updateMode(_ newMode: ProxyMode) {
        mode = newMode
        if isRunning {
            Task {
                try? await api.setMode(newMode)
            }
        }
    }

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
            }
        }
    }
}

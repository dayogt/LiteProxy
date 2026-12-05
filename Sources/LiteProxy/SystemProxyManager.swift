import Foundation

enum SystemProxyManager {
    private static let bypassDomains = [
        "127.0.0.1",
        "localhost",
        "*.local",
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "100.64.0.0/10",
        "*.ts.net"
    ]

    private static func runNetworkSetup(_ args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    private static func activeServices() -> [String] {
        let out = runNetworkSetup(["-listallnetworkservices"])
        return out
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("An asterisk") && !$0.hasPrefix("*") }
            .filter { service in
                let lower = service.lowercased()
                return lower.contains("wi-fi") || lower.contains("ethernet") || lower.contains("usb") || lower.contains("thunderbolt") || lower.contains("lan")
            }
    }

    static func enable(port: Int, bypassDomains: [String] = UserConfigStore.defaultBypassDomains) {
        let services = activeServices()
        let portStr = String(port)
        let domains = bypassDomains.isEmpty ? UserConfigStore.defaultBypassDomains : bypassDomains
        for svc in services {
            _ = runNetworkSetup(["-setwebproxy", svc, "127.0.0.1", portStr])
            _ = runNetworkSetup(["-setsecurewebproxy", svc, "127.0.0.1", portStr])
            _ = runNetworkSetup(["-setsocksfirewallproxy", svc, "127.0.0.1", portStr])
            _ = runNetworkSetup(["-setwebproxystate", svc, "on"])
            _ = runNetworkSetup(["-setsecurewebproxystate", svc, "on"])
            _ = runNetworkSetup(["-setsocksfirewallproxystate", svc, "on"])
            _ = runNetworkSetup(["-setproxybypassdomains", svc] + domains)
        }
    }

    static func disable() {
        let services = activeServices()
        for svc in services {
            _ = runNetworkSetup(["-setwebproxystate", svc, "off"])
            _ = runNetworkSetup(["-setsecurewebproxystate", svc, "off"])
            _ = runNetworkSetup(["-setsocksfirewallproxystate", svc, "off"])
        }
    }
}

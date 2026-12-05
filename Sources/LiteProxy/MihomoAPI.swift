import Foundation

struct ProxyGroupInfo: Identifiable, Sendable {
    let name: String
    let type: String
    let now: String
    let all: [String]
    var id: String { name }
}

struct NodeInfo: Identifiable, Sendable {
    let name: String
    let type: String
    let alive: Bool
    /// Last delay from mihomo history: nil = never tested, 0 = timeout
    let historyDelay: Int?
    let udp: Bool
    /// Non-nil when the node comes from `proxy-providers`
    let providerName: String?
    var id: String { name }
}

struct ConnectionSample: Identifiable, Sendable {
    let id: String
    let up: Int64
    let down: Int64
    let node: String
    let host: String
    let network: String
    let rule: String
    let chains: [String]
    let process: String
}

struct TrafficStats: Sendable {
    var up: Int64 = 0
    var down: Int64 = 0
}

enum ProxyMode: String, CaseIterable, Identifiable, Sendable {
    case rule = "rule"
    case global = "global"
    case direct = "direct"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rule: return tr("规则", "Rule")
        case .global: return tr("全局", "Global")
        case .direct: return tr("直连", "Direct")
        }
    }
}

final class MihomoAPI: Sendable {
    static let groupTypes: Set<String> = ["Selector", "URLTest", "Fallback", "LoadBalance", "Relay"]
    static let builtinTypes: Set<String> = ["Direct", "Reject", "RejectDrop", "Pass", "Compatible", "Dns"]

    let baseURL: URL
    let secret: String

    init(port: Int = 19090, secret: String) {
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
        self.secret = secret
    }

    /// Percent-encode a proxy/group name for use as a single path segment
    private func enc(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%;")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func makeRequest(_ pathAndQuery: String, method: String = "GET", body: Data? = nil, timeout: Double = 5) -> URLRequest {
        var req = URLRequest(url: URL(string: "\(baseURL.absoluteString)/\(pathAndQuery)")!)
        req.httpMethod = method
        req.timeoutInterval = timeout
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    func fetchAll() async throws -> (groups: [ProxyGroupInfo], nodes: [NodeInfo], globalAll: Set<String>) {
        let (data, _) = try await URLSession.shared.data(for: makeRequest("proxies"))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let proxies = root["proxies"] as? [String: [String: Any]] else {
            return ([], [], [])
        }

        var groups: [ProxyGroupInfo] = []
        var nodeMap: [String: NodeInfo] = [:]
        var globalAll: Set<String> = []

        for (name, info) in proxies {
            guard let type = info["type"] as? String else { continue }
            if Self.groupTypes.contains(type) {
                let all = info["all"] as? [String] ?? []
                if name == "GLOBAL" {
                    globalAll = Set(all)
                    continue
                }
                let now = info["now"] as? String ?? all.first ?? ""
                groups.append(ProxyGroupInfo(name: name, type: type, now: now, all: all))
            } else if Self.builtinTypes.contains(type) {
                continue
            } else {
                let history = info["history"] as? [[String: Any]] ?? []
                let last = history.last?["delay"] as? Int
                let prov = info["provider-name"] as? String
                nodeMap[name] = NodeInfo(
                    name: name,
                    type: type,
                    alive: info["alive"] as? Bool ?? true,
                    historyDelay: last,
                    udp: info["udp"] as? Bool ?? false,
                    providerName: (prov?.isEmpty == false) ? prov : nil
                )
            }
        }

        // Also fetch nodes from `proxy-providers` (Mihomo does not list provider nodes at top-level /proxies)
        if let (provData, _) = try? await URLSession.shared.data(for: makeRequest("providers/proxies")),
           let provRoot = try? JSONSerialization.jsonObject(with: provData) as? [String: Any],
           let providers = provRoot["providers"] as? [String: [String: Any]] {
            for (provName, provInfo) in providers {
                let vehicle = provInfo["vehicleType"] as? String ?? ""
                if vehicle == "Compatible" { continue }
                guard let provProxies = provInfo["proxies"] as? [[String: Any]] else { continue }
                for p in provProxies {
                    guard let name = p["name"] as? String,
                          let type = p["type"] as? String,
                          !Self.groupTypes.contains(type),
                          !Self.builtinTypes.contains(type) else { continue }
                    let history = p["history"] as? [[String: Any]] ?? []
                    let last = history.last?["delay"] as? Int
                    nodeMap[name] = NodeInfo(
                        name: name,
                        type: type,
                        alive: p["alive"] as? Bool ?? true,
                        historyDelay: last,
                        udp: p["udp"] as? Bool ?? false,
                        providerName: provName
                    )
                }
            }
        }

        return (
            groups.sorted { $0.name < $1.name },
            nodeMap.values.sorted { $0.name < $1.name },
            globalAll
        )
    }

    func fetchGroups() async throws -> [ProxyGroupInfo] {
        try await fetchAll().groups
    }

    func fetchNow(group: String) async -> String? {
        guard let (data, _) = try? await URLSession.shared.data(for: makeRequest("proxies/\(enc(group))")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["now"] as? String
    }

    @discardableResult
    func selectNode(group: String, node: String) async -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: ["name": node]) else { return false }
        let req = makeRequest("proxies/\(enc(group))", method: "PUT", body: body)
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode else {
            return false
        }
        return (200..<300).contains(code)
    }

    func testDelay(node: String, providerName: String? = nil, url testURL: String = "https://www.gstatic.com/generate_204", timeoutMs: Int = 5000) async -> Int? {
        let encodedTestURL = testURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? testURL
        let path: String
        if let prov = providerName, !prov.isEmpty {
            path = "providers/proxies/\(enc(prov))/\(enc(node))/healthcheck?timeout=\(timeoutMs)&url=\(encodedTestURL)"
        } else {
            path = "proxies/\(enc(node))/delay?timeout=\(timeoutMs)&url=\(encodedTestURL)"
        }
        let req = makeRequest(path, timeout: Double(timeoutMs) / 1000.0 + 1.5)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let delay = json["delay"] as? Int, delay > 0 else {
                return nil
            }
            return delay
        } catch {
            return nil
        }
    }

    func fetchConnections() async throws -> [ConnectionSample] {
        let (data, _) = try await URLSession.shared.data(for: makeRequest("connections"))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let conns = root["connections"] as? [[String: Any]] else {
            return []
        }
        return conns.compactMap { c in
            guard let id = c["id"] as? String else { return nil }
            let up = (c["upload"] as? NSNumber)?.int64Value ?? 0
            let down = (c["download"] as? NSNumber)?.int64Value ?? 0
            let chains = c["chains"] as? [String] ?? []
            let node = chains.first ?? "DIRECT"
            let meta = c["metadata"] as? [String: Any] ?? [:]
            let rawHost = (meta["host"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (meta["destinationIP"] as? String)
                ?? "-"
            let port = meta["destinationPort"] as? String ?? ""
            let host = port.isEmpty ? rawHost : "\(rawHost):\(port)"
            let network = (meta["network"] as? String ?? "tcp").uppercased()
            let ruleType = c["rule"] as? String ?? ""
            let rulePayload = c["rulePayload"] as? String ?? ""
            let rule = rulePayload.isEmpty ? ruleType : "\(ruleType) (\(rulePayload))"
            let process = meta["process"] as? String ?? ""
            return ConnectionSample(
                id: id,
                up: up,
                down: down,
                node: node,
                host: host,
                network: network,
                rule: rule,
                chains: chains,
                process: process
            )
        }
    }

    func closeConnection(id: String) async {
        _ = try? await URLSession.shared.data(for: makeRequest("connections/\(enc(id))", method: "DELETE"))
    }

    func closeAllConnections() async {
        _ = try? await URLSession.shared.data(for: makeRequest("connections", method: "DELETE"))
    }

    func fetchVersion() async -> String? {
        guard let (data, resp) = try? await URLSession.shared.data(for: makeRequest("version")),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["version"] as? String
    }

    func setMode(_ mode: ProxyMode) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["mode": mode.rawValue])
        _ = try await URLSession.shared.data(for: makeRequest("configs", method: "PATCH", body: body))
    }

    func checkHealth() async -> Bool {
        do {
            let (_, resp) = try await URLSession.shared.data(for: makeRequest("version"))
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
}

import Foundation

enum RuleType: String, CaseIterable, Identifiable, Codable, Sendable {
    case domain = "DOMAIN"
    case domainSuffix = "DOMAIN-SUFFIX"
    case domainKeyword = "DOMAIN-KEYWORD"
    case ipCidr = "IP-CIDR"
    case processName = "PROCESS-NAME"

    var id: String { rawValue }
}

struct UserRule: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var enabled: Bool = true
    var type: RuleType = .domainSuffix
    var value: String
    var action: String = "DIRECT"

    var yamlLine: String {
        let cleanVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAct = action.trimmingCharacters(in: .whitespacesAndNewlines)
        if type == .ipCidr {
            return "  - \(type.rawValue),\(cleanVal),\(cleanAct),no-resolve"
        }
        return "  - \(type.rawValue),\(cleanVal),\(cleanAct)"
    }
}

struct SubscriptionMeta: Codable, Hashable, Sendable {
    var url: String
    var updatedAt: Date?
    var upload: Int64?
    var download: Int64?
    var total: Int64?
    var expire: Date?

    var usedBytes: Int64? {
        guard let u = upload, let d = download else { return nil }
        return u + d
    }
}

enum UserConfigStore {
    static let defaultBypassDomains: [String] = [
        "127.0.0.1",
        "localhost",
        "*.local",
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "100.64.0.0/10",
        "*.ts.net"
    ]

    static func loadRules(from url: URL) -> [UserRule] {
        guard let data = try? Data(contentsOf: url),
              let rules = try? JSONDecoder().decode([UserRule].self, from: data) else {
            return []
        }
        return rules
    }

    static func saveRules(_ rules: [UserRule], to url: URL) {
        if let data = try? JSONEncoder().encode(rules) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadBypassDomains(from url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([String].self, from: data),
              !list.isEmpty else {
            return defaultBypassDomains
        }
        return list
    }

    static func saveBypassDomains(_ domains: [String], to url: URL) {
        if let data = try? JSONEncoder().encode(domains) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadSubscriptions(from url: URL) -> [String: SubscriptionMeta] {
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: SubscriptionMeta].self, from: data) else {
            return [:]
        }
        return map
    }

    static func saveSubscriptions(_ map: [String: SubscriptionMeta], to url: URL) {
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Parses Clash/Mihomo `Subscription-Userinfo: upload=...; download=...; total=...; expire=...`
    static func parseSubscriptionUserinfo(_ header: String?) -> (upload: Int64?, download: Int64?, total: Int64?, expire: Date?) {
        guard let header, !header.isEmpty else { return (nil, nil, nil, nil) }
        var dict: [String: Int64] = [:]
        for part in header.components(separatedBy: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).components(separatedBy: "=")
            if kv.count == 2, let num = Int64(kv[1].trimmingCharacters(in: .whitespaces)) {
                dict[kv[0].lowercased()] = num
            }
        }
        let expireDate = dict["expire"].flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        return (dict["upload"], dict["download"], dict["total"], expireDate)
    }
}

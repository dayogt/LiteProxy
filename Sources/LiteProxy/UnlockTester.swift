import Foundation

enum UnlockState: Sendable {
    case unlocked(String)
    case partial(String)
    case blocked(String)
    case failed(String)
}

struct UnlockResult: Identifiable, Sendable {
    let id: String
    let name: String
    let state: UnlockState
}

struct IPCleanReport: Sendable {
    /// 0...100, higher is cleaner
    let score: Int
    let grade: String
    let ipType: String
    let asn: String
    let riskTags: [String]
    let abuserScore: String?
}

struct ExitInfo: Sendable {
    let ip: String
    let location: String
    let org: String
    let cleanReport: IPCleanReport?
}

enum UnlockTester {
    private static func makeProxiedSession(port: Int) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 10
        cfg.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: port
        ]
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        return URLSession(configuration: cfg)
    }

    private static func fetch(_ session: URLSession, urlStr: String) async -> (Int, String, URL?)? {
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let body = String(data: data.prefix(65536), encoding: .utf8) ?? ""
            return (code, body, resp.url)
        } catch {
            return nil
        }
    }

    static func runAll(proxyPort: Int) async -> (ExitInfo?, [UnlockResult]) {
        let session = makeProxiedSession(port: proxyPort)
        defer { session.invalidateAndCancel() }

        async let exitTask = checkExitInfo(session)
        async let chatgptTask = checkChatGPT(session)
        async let claudeTask = checkClaude(session)
        async let geminiTask = checkGemini(session)
        async let netflixTask = checkNetflix(session)
        async let youtubeTask = checkYouTube(session)
        async let disneyTask = checkDisney(session)
        async let tiktokTask = checkTikTok(session)

        let exitInfo = await exitTask
        let results = await [
            chatgptTask,
            claudeTask,
            geminiTask,
            netflixTask,
            youtubeTask,
            disneyTask,
            tiktokTask
        ]
        return (exitInfo, results)
    }

    private static func checkExitInfo(_ session: URLSession) async -> ExitInfo? {
        guard let (code, body, _) = await fetch(session, urlStr: "https://ipinfo.io/json"),
              code == 200,
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let ip = json["ip"] as? String ?? "-"
        let city = json["city"] as? String ?? ""
        let country = json["country"] as? String ?? ""
        let org = json["org"] as? String ?? ""
        let loc = [country, city].filter { !$0.isEmpty }.joined(separator: " · ")
        let clean = await checkIPCleanScore(session, ip: ip, fallbackOrg: org)
        return ExitInfo(ip: ip, location: loc, org: org, cleanReport: clean)
    }

    private static func checkIPCleanScore(_ session: URLSession, ip: String, fallbackOrg: String) async -> IPCleanReport? {
        guard ip != "-" else { return nil }

        // Primary: proxycheck.io HTTPS risk & proxy/VPN/type API (free, no key, valid TLS)
        if let report = await checkViaProxyCheck(session, ip: ip, fallbackOrg: fallbackOrg) {
            return report
        }

        // Secondary: ipapi.is
        if let report = await checkViaIPApiIs(session, ip: ip, fallbackOrg: fallbackOrg) {
            return report
        }

        // Tertiary: heuristic fallback from ipinfo org string so score is always available
        let lowerOrg = fallbackOrg.lowercased()
        let isCloud = ["amazon", "aws", "google", "oracle", "digitalocean", "vultr", "linode", "hetzner", "ovh", "cloudflare", "microsoft", "azure", "alibaba", "tencent", "choopa", "m247", "datacamp", "cdn77"].contains { lowerOrg.contains($0) }
        let score = isCloud ? 65 : 85
        return IPCleanReport(
            score: score,
            grade: gradeLabel(for: score),
            ipType: isCloud ? tr("机房 IP", "Hosting/DC") : tr("常规网络", "Standard"),
            asn: fallbackOrg,
            riskTags: isCloud ? [tr("机房", "Datacenter")] : [],
            abuserScore: nil
        )
    }

    private static func checkViaProxyCheck(_ session: URLSession, ip: String, fallbackOrg: String) async -> IPCleanReport? {
        guard let (code, body, _) = await fetch(session, urlStr: "https://proxycheck.io/v2/\(ip)?vpn=1&asn=1&risk=1"),
              code == 200,
              let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["status"] as? String) == "ok",
              let info = root[ip] as? [String: Any] else {
            return nil
        }

        let risk = (info["risk"] as? NSNumber)?.intValue ?? 0
        let isProxy = (info["proxy"] as? String)?.lowercased() == "yes"
        let rawType = (info["type"] as? String) ?? ""
        let lowerType = rawType.lowercased()
        let asn = info["asn"] as? String ?? ""
        let provider = (info["provider"] as? String) ?? (info["organisation"] as? String) ?? fallbackOrg

        let score = max(0, min(100, 100 - risk))
        var tags: [String] = []
        if isProxy {
            if !rawType.isEmpty {
                tags.append(rawType)
            } else {
                tags.append("Proxy")
            }
        }
        if lowerType.contains("hosting") || lowerType.contains("datacenter") {
            if !tags.contains(where: { $0.lowercased().contains("hosting") }) {
                tags.append(tr("机房", "Hosting"))
            }
        }

        let ipType: String
        if lowerType.contains("vpn") {
            ipType = "VPN"
        } else if lowerType.contains("tor") {
            ipType = "Tor"
        } else if lowerType.contains("hosting") || lowerType.contains("datacenter") {
            ipType = tr("机房 IP", "Hosting/DC")
        } else if lowerType.contains("wireless") || lowerType.contains("mobile") {
            ipType = tr("移动网络", "Mobile")
        } else if lowerType.contains("residential") || (!isProxy && risk < 25) {
            ipType = tr("住宅/ISP", "Residential/ISP")
        } else if lowerType.contains("business") {
            ipType = tr("商业宽带", "Business")
        } else {
            ipType = rawType.isEmpty ? tr("常规网络", "Standard") : rawType
        }

        let asnLabel = [asn, provider].filter { !$0.isEmpty }.joined(separator: " ")
        return IPCleanReport(
            score: score,
            grade: gradeLabel(for: score),
            ipType: ipType,
            asn: asnLabel,
            riskTags: tags,
            abuserScore: "risk \(risk)%"
        )
    }

    private static func checkViaIPApiIs(_ session: URLSession, ip: String, fallbackOrg: String) async -> IPCleanReport? {
        guard let (code, body, _) = await fetch(session, urlStr: "https://api.ipapi.is/?q=\(ip)"),
              code == 200,
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let isDatacenter = json["is_datacenter"] as? Bool ?? false
        let isVPN = json["is_vpn"] as? Bool ?? false
        let isProxy = json["is_proxy"] as? Bool ?? false
        let isTor = json["is_tor"] as? Bool ?? false
        let isAbuser = json["is_abuser"] as? Bool ?? false
        let isMobile = json["is_mobile"] as? Bool ?? false

        let asnDict = json["asn"] as? [String: Any]
        let companyDict = json["company"] as? [String: Any]
        let asnNum = (asnDict?["asn"] as? Int).map { "AS\($0)" } ?? ""
        let asnOrg = (asnDict?["org"] as? String) ?? fallbackOrg
        let asnType = (asnDict?["type"] as? String)?.lowercased()
            ?? (companyDict?["type"] as? String)?.lowercased()
            ?? ""
        let abuserStr = (asnDict?["abuser_score"] as? String) ?? (companyDict?["abuser_score"] as? String)

        var score = 100
        var tags: [String] = []

        if isTor { score -= 45; tags.append("Tor") }
        if isAbuser { score -= 35; tags.append(tr("滥用记录", "Abuser")) }
        if isProxy { score -= 20; tags.append("Proxy") }
        if isVPN { score -= 15; tags.append("VPN") }
        if isDatacenter || asnType == "hosting" { score -= 15; tags.append(tr("机房", "Datacenter")) }

        if let abuser = abuserStr?.lowercased() {
            if abuser.contains("very high") { score -= 30 }
            else if abuser.contains("high") { score -= 20 }
            else if abuser.contains("elevated") { score -= 12 }
            else if abuser.contains("low") && !abuser.contains("very low") { score -= 5 }
        }

        score = max(0, min(100, score))

        let ipType: String
        if isMobile {
            ipType = tr("移动网络", "Mobile")
        } else if isDatacenter || asnType == "hosting" {
            ipType = tr("机房 IP", "Hosting/DC")
        } else if asnType == "isp" || (!isDatacenter && !isVPN && !isProxy) {
            ipType = tr("住宅/ISP", "Residential/ISP")
        } else if asnType == "business" {
            ipType = tr("商业宽带", "Business")
        } else {
            ipType = asnType.isEmpty ? tr("未知", "Unknown") : asnType.uppercased()
        }

        let asnLabel = [asnNum, asnOrg].filter { !$0.isEmpty }.joined(separator: " ")
        return IPCleanReport(
            score: score,
            grade: gradeLabel(for: score),
            ipType: ipType,
            asn: asnLabel,
            riskTags: tags,
            abuserScore: abuserStr
        )
    }

    private static func gradeLabel(for score: Int) -> String {
        if score >= 85 { return tr("极佳", "Clean") }
        if score >= 70 { return tr("良好", "Good") }
        if score >= 50 { return tr("一般", "Moderate") }
        return tr("高风险", "Risky")
    }

    private static func checkChatGPT(_ session: URLSession) async -> UnlockResult {
        guard let (code, body, _) = await fetch(session, urlStr: "https://chatgpt.com/cdn-cgi/trace") else {
            return UnlockResult(id: "chatgpt", name: "ChatGPT", state: .failed(tr("超时", "Timeout")))
        }
        let loc = extractTraceField("loc", from: body) ?? ""
        if code == 200 && !loc.isEmpty {
            let blockedLocs = Set(["CN", "HK", "MO", "RU", "BY", "KP", "IR", "SY"])
            if blockedLocs.contains(loc) {
                return UnlockResult(id: "chatgpt", name: "ChatGPT", state: .blocked(tr("不支持 (\(loc))", "Blocked (\(loc))")))
            }
            return UnlockResult(id: "chatgpt", name: "ChatGPT", state: .unlocked(tr("可用 (\(loc))", "OK (\(loc))")))
        }
        return UnlockResult(id: "chatgpt", name: "ChatGPT", state: .failed("HTTP \(code)"))
    }

    private static func checkClaude(_ session: URLSession) async -> UnlockResult {
        guard let (code, body, finalURL) = await fetch(session, urlStr: "https://claude.ai/cdn-cgi/trace") else {
            return UnlockResult(id: "claude", name: "Claude", state: .failed(tr("超时", "Timeout")))
        }
        let loc = extractTraceField("loc", from: body) ?? ""
        let blockedLocs = Set(["CN", "HK", "MO", "RU", "BY", "KP", "IR", "SY"])
        if let u = finalURL?.absoluteString, u.contains("unavailable") {
            return UnlockResult(id: "claude", name: "Claude", state: .blocked(tr("不可用", "Unavailable")))
        }
        if code == 200 && !loc.isEmpty {
            if blockedLocs.contains(loc) {
                return UnlockResult(id: "claude", name: "Claude", state: .blocked(tr("不支持 (\(loc))", "Blocked (\(loc))")))
            }
            return UnlockResult(id: "claude", name: "Claude", state: .unlocked(tr("可用 (\(loc))", "OK (\(loc))")))
        }
        return UnlockResult(id: "claude", name: "Claude", state: .failed("HTTP \(code)"))
    }

    private static func checkGemini(_ session: URLSession) async -> UnlockResult {
        guard let (code, body, finalURL) = await fetch(session, urlStr: "https://gemini.google.com/") else {
            return UnlockResult(id: "gemini", name: "Gemini", state: .failed(tr("超时", "Timeout")))
        }
        if let u = finalURL?.absoluteString, u.contains("unsupported") {
            return UnlockResult(id: "gemini", name: "Gemini", state: .blocked(tr("地区不支持", "Unsupported")))
        }
        if code == 200 {
            if body.contains("45631641,null,true") || body.contains("gemini.google.com") {
                return UnlockResult(id: "gemini", name: "Gemini", state: .unlocked(tr("可用", "OK")))
            }
            return UnlockResult(id: "gemini", name: "Gemini", state: .partial(tr("可访问", "Reachable")))
        }
        return UnlockResult(id: "gemini", name: "Gemini", state: .blocked("HTTP \(code)"))
    }

    private static func checkNetflix(_ session: URLSession) async -> UnlockResult {
        // 81280792 is a non-original licensed title; 80018499 is a Netflix Original
        guard let (code1, _, _) = await fetch(session, urlStr: "https://www.netflix.com/title/81280792") else {
            return UnlockResult(id: "netflix", name: "Netflix", state: .failed(tr("超时", "Timeout")))
        }
        if code1 == 200 {
            return UnlockResult(id: "netflix", name: "Netflix", state: .unlocked(tr("完整解锁", "Full")))
        }
        if code1 == 404 {
            if let (code2, _, _) = await fetch(session, urlStr: "https://www.netflix.com/title/80018499"), code2 == 200 {
                return UnlockResult(id: "netflix", name: "Netflix", state: .partial(tr("仅自制剧", "Originals")))
            }
            return UnlockResult(id: "netflix", name: "Netflix", state: .blocked(tr("不可用", "Blocked")))
        }
        return UnlockResult(id: "netflix", name: "Netflix", state: .blocked("HTTP \(code1)"))
    }

    private static func checkYouTube(_ session: URLSession) async -> UnlockResult {
        guard let (code, body, _) = await fetch(session, urlStr: "https://www.youtube.com/premium") else {
            return UnlockResult(id: "youtube", name: "YouTube", state: .failed(tr("超时", "Timeout")))
        }
        if code != 200 {
            return UnlockResult(id: "youtube", name: "YouTube", state: .failed("HTTP \(code)"))
        }
        if body.contains("YouTube Premium is not available in your country") {
            return UnlockResult(id: "youtube", name: "YouTube", state: .blocked(tr("Premium 不可用", "No Premium")))
        }
        if let range = body.range(of: #""INNERTUBE_CONTEXT_GL":"([A-Z]{2})""#, options: .regularExpression) {
            let match = String(body[range])
            let region = match.components(separatedBy: "\"").dropLast().last ?? "OK"
            return UnlockResult(id: "youtube", name: "YouTube", state: .unlocked(tr("可用 (\(region))", "OK (\(region))")))
        }
        return UnlockResult(id: "youtube", name: "YouTube", state: .unlocked(tr("可用", "OK")))
    }

    private static func checkDisney(_ session: URLSession) async -> UnlockResult {
        guard let (code, body, finalURL) = await fetch(session, urlStr: "https://www.disneyplus.com/") else {
            return UnlockResult(id: "disney", name: "Disney+", state: .failed(tr("超时", "Timeout")))
        }
        if let u = finalURL?.absoluteString, u.contains("unavailable") {
            return UnlockResult(id: "disney", name: "Disney+", state: .blocked(tr("地区不支持", "Unsupported")))
        }
        if code == 200 && !body.localizedCaseInsensitiveContains("not available in your region") {
            return UnlockResult(id: "disney", name: "Disney+", state: .unlocked(tr("可用", "OK")))
        }
        return UnlockResult(id: "disney", name: "Disney+", state: .blocked(tr("不可用 (\(code))", "Blocked (\(code))")))
    }

    private static func checkTikTok(_ session: URLSession) async -> UnlockResult {
        guard let (code, body, _) = await fetch(session, urlStr: "https://www.tiktok.com/") else {
            return UnlockResult(id: "tiktok", name: "TikTok", state: .failed(tr("超时", "Timeout")))
        }
        if code == 200 {
            if let range = body.range(of: #""region":"([A-Z]{2})""#, options: .regularExpression) {
                let match = String(body[range])
                let region = match.components(separatedBy: "\"").dropLast().last ?? "OK"
                return UnlockResult(id: "tiktok", name: "TikTok", state: .unlocked(tr("可用 (\(region))", "OK (\(region))")))
            }
            return UnlockResult(id: "tiktok", name: "TikTok", state: .unlocked(tr("可用", "OK")))
        }
        return UnlockResult(id: "tiktok", name: "TikTok", state: .blocked(tr("不可用 (\(code))", "Blocked (\(code))")))
    }

    private static func extractTraceField(_ key: String, from body: String) -> String? {
        for line in body.components(separatedBy: .newlines) {
            if line.hasPrefix("\(key)=") {
                return String(line.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }
}

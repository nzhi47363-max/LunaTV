import Foundation
import Network

/// 本地轻量级 HLS 智能去广告代理（基于 Apple Network.framework，零第三方依赖，iOS / iPadOS / macOS 通用）
/// 仅拦截和清洗 .m3u8 播放列表，视频分片 (.ts) 仍由 AVPlayer 直接高速拉取，几乎零内存与 CPU 开销。
final class AdBlockProxy {
    static let shared = AdBlockProxy()

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "lunatv.adblock.proxy", qos: .userInitiated)
    private(set) var port: UInt16 = 0

    private let directSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        // Bypass system proxy on macOS/iOS so domestic video CDNs load directly when possible
        cfg.connectionProxyDictionary = [:]
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        ]
        return URLSession(configuration: cfg)
    }()

    private init() {
        start()
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: .any)
            l.stateUpdateHandler = { [weak self] state in
                if case .ready = state, let p = l.port?.rawValue {
                    self?.port = p
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            l.start(queue: queue)
            listener = l
        } catch {
            print("AdBlockProxy failed to start: \(error)")
        }
    }

    func proxiedURL(for originalURL: String, enableAdBlock: Bool) -> URL? {
        guard enableAdBlock, port > 0 else {
            return URL(string: originalURL)
        }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(port)
        comps.path = "/playlist.m3u8"
        comps.queryItems = [URLQueryItem(name: "url", value: originalURL)]
        return comps.url
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, error in
            guard let self = self, let data = data, error == nil,
                  let reqText = String(data: data, encoding: .utf8),
                  let firstLine = reqText.components(separatedBy: "\r\n").first else {
                conn.cancel()
                return
            }

            let parts = firstLine.components(separatedBy: " ")
            guard parts.count >= 2 else {
                self.sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }

            let pathAndQuery = parts[1]
            guard let comps = URLComponents(string: "http://127.0.0.1\(pathAndQuery)"),
                  let targetStr = comps.queryItems?.first(where: { $0.name == "url" })?.value,
                  let targetURL = URL(string: targetStr) else {
                self.sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }

            Task {
                await self.serveCleanedM3U8(conn: conn, targetURL: targetURL)
            }
        }
    }

    private func serveCleanedM3U8(conn: NWConnection, targetURL: URL) async {
        do {
            let (data, response) = try await directSession.data(from: targetURL)
            let finalURL = response.url ?? targetURL
            guard let text = String(data: data, encoding: .utf8),
                  text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
                sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl", body: data)
                return
            }

            let cleaned = cleanAndRewriteM3U8(text, baseURL: finalURL)
            let body = Data(cleaned.utf8)
            sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: body)
        } catch {
            // Fallback: redirect AVPlayer to original URL
            let header = "HTTP/1.1 302 Found\r\nLocation: \(targetURL.absoluteString)\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in conn.cancel() })
        }
    }

    private func sendResponse(conn: NWConnection, status: String, contentType: String, body: Data) {
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Access-Control-Allow-Origin: *",
            "Cache-Control: no-cache",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var payload = Data(headers.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: - Smart M3U8 Ad Filter

    private static let adKeywords = ["adjump", "advert", "guanggao", "sponsor", "preroll", "midroll", "/ad/", "/ads/"]

    private func cleanAndRewriteM3U8(_ content: String, baseURL: URL) -> String {
        // Master playlist: rewrite sub-playlist URLs back through our local proxy
        if content.contains("#EXT-X-STREAM-INF") && !content.contains("#EXTINF:") {
            return content.components(separatedBy: .newlines).map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return line }
                if let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
                   let proxied = proxiedURL(for: resolved.absoluteString, enableAdBlock: true) {
                    return proxied.absoluteString
                }
                return line
            }.joined(separator: "\n")
        }

        // Media playlist: split by #EXT-X-DISCONTINUITY and drop outlier short ad blocks
        struct Segment {
            var lines: [String]
            var duration: Double
            var resolvedURL: String
            var signature: String
            var isExplicitAd: Bool
        }
        struct Section {
            var hadDiscontinuity: Bool
            var segments: [Segment]
        }

        var headerLines: [String] = []
        var footerLines: [String] = []
        var sections: [Section] = []
        var currentSection: Section?
        var pendingLines: [String] = []
        var pendingDuration: Double = 0
        var inBody = false

        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed == "#EXT-X-ENDLIST" {
                footerLines.append(trimmed)
                continue
            }
            if trimmed.hasPrefix("#EXT-X-DISCONTINUITY") {
                inBody = true
                if let cur = currentSection { sections.append(cur) }
                currentSection = Section(hadDiscontinuity: true, segments: [])
                continue
            }
            if trimmed.hasPrefix("#EXTINF:") {
                inBody = true
                if currentSection == nil {
                    currentSection = Section(hadDiscontinuity: false, segments: [])
                }
                let durStr = trimmed.dropFirst("#EXTINF:".count).split(separator: ",").first.map(String.init) ?? "0"
                pendingDuration = Double(durStr) ?? 0
                pendingLines.append(line)
                continue
            }
            if !inBody {
                headerLines.append(rewriteTagURI(line, baseURL: baseURL))
                continue
            }
            if trimmed.hasPrefix("#") {
                pendingLines.append(rewriteTagURI(line, baseURL: baseURL))
                continue
            }

            // Segment URI line -> resolve to absolute URL
            let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL.absoluteString ?? trimmed
            pendingLines.append(resolved)
            let lower = resolved.lowercased()
            let isExplicitAd = Self.adKeywords.contains(where: { lower.contains($0) })
            let sig = segmentSignature(resolved)
            if currentSection == nil {
                currentSection = Section(hadDiscontinuity: false, segments: [])
            }
            currentSection?.segments.append(Segment(
                lines: pendingLines,
                duration: pendingDuration,
                resolvedURL: resolved,
                signature: sig,
                isExplicitAd: isExplicitAd
            ))
            pendingLines = []
            pendingDuration = 0
        }
        if let cur = currentSection { sections.append(cur) }

        // Dominant signature by total duration
        var sigDur: [String: Double] = [:]
        for sec in sections {
            for seg in sec.segments where !seg.isExplicitAd {
                sigDur[seg.signature, default: 0] += max(seg.duration, 1)
            }
        }
        let dominantSig = sigDur.max(by: { $0.value < $1.value })?.key ?? ""

        var out: [String] = headerLines
        let multiSection = sections.count > 1

        for sec in sections where !sec.segments.isEmpty {
            let totalDur = sec.segments.reduce(0) { $0 + $1.duration }
            let hasDominant = sec.segments.contains(where: { $0.signature == dominantSig })
            if multiSection && !dominantSig.isEmpty && !hasDominant && totalDur <= 65 && sec.segments.count <= 25 {
                continue
            }
            let kept = sec.segments.filter { !$0.isExplicitAd }
            if kept.isEmpty { continue }
            if sec.hadDiscontinuity && out.count > headerLines.count {
                out.append("#EXT-X-DISCONTINUITY")
            }
            for seg in kept {
                out.append(contentsOf: seg.lines)
            }
        }
        out.append(contentsOf: footerLines)
        return out.joined(separator: "\n")
    }

    private func rewriteTagURI(_ line: String, baseURL: URL) -> String {
        guard let range = line.range(of: "URI=\""),
              let endQuote = line[range.upperBound...].firstIndex(of: "\"") else {
            return line
        }
        let rawURI = String(line[range.upperBound..<endQuote])
        guard let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL.absoluteString else {
            return line
        }
        return line.replacingCharacters(in: range.upperBound..<endQuote, with: resolved)
    }

    private func segmentSignature(_ urlStr: String) -> String {
        guard let u = URL(string: urlStr) else { return "unknown" }
        let host = u.host ?? ""
        let path = u.path
        let dir = (path as NSString).deletingLastPathComponent
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let shape: String
        if base.count >= 16 && base.count <= 64 && base.allSatisfy({ $0.isHexDigit }) {
            shape = "hex:\(base.count)"
        } else if let firstDigit = base.firstIndex(where: { $0.isNumber }),
                  base[firstDigit...].allSatisfy({ $0.isNumber }) {
            shape = "seq:\(base[..<firstDigit])"
        } else {
            shape = "other"
        }
        return "\(host)\(dir)|\(shape)"
    }
}

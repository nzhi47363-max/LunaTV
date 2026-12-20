import Foundation
import Network

/// 本地轻量级 HLS 直连 & 智能去广告代理（基于 Apple Network.framework，零第三方依赖，iOS / iPadOS / macOS 通用）
/// 1. 绕过系统代理直连国内视频 CDN（解决 Mac 开启 Clash/Mihomo 系统代理时 AVPlayer 拉流超时的问题）；
/// 2. 自动清洗 .m3u8 中的插播广告分片，并重写子列表、密钥和 .ts 分片走本机直连中转。
final class AdBlockProxy {
    static let shared = AdBlockProxy()

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "lunatv.adblock.proxy", qos: .userInitiated)
    private(set) var port: UInt16 = 0
    private let readySem = DispatchSemaphore(value: 0)
    private var isReady = false

    // 高速 6 路并发预取与 96 MB 内存 LRU 缓存（突破免费 CDN 单连接限速）
    private let cacheLock = NSLock()
    private var segmentCache: [String: UpstreamResponse] = [:]
    private var cacheOrder: [String] = []
    private var cacheBytes: Int = 0
    private let maxCacheBytes: Int = 96 * 1024 * 1024
    private var inFlightTasks: [String: Task<UpstreamResponse, Error>] = [:]
    private var playlistSegments: [String] = []
    private var segmentIndexMap: [String: Int] = [:]

    private let directSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 60
        // 强制绕过系统代理，直接连接国内视频 CDN
        cfg.connectionProxyDictionary = [
            "HTTPEnable": 0,
            "HTTPSEnable": 0,
            "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0
        ]
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Safari/537.36",
            "Accept": "*/*"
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
                guard let self = self else { return }
                if case .ready = state, let p = l.port?.rawValue {
                    self.port = p
                    if !self.isReady {
                        self.isReady = true
                        self.readySem.signal()
                    }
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

    private func ensurePort() -> UInt16 {
        if port == 0 {
            start()
            _ = readySem.wait(timeout: .now() + 2.0)
        }
        return port
    }

    func proxiedURL(for originalURL: String, enableAdBlock: Bool) -> URL? {
        let p = ensurePort()
        guard p > 0 else { return URL(string: originalURL) }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(p)
        comps.path = "/playlist.m3u8"
        comps.queryItems = [
            URLQueryItem(name: "url", value: originalURL),
            URLQueryItem(name: "adblock", value: enableAdBlock ? "1" : "0")
        ]
        return comps.url
    }

    private func segmentProxyURL(for originalURL: String) -> String {
        let p = port
        guard p > 0 else { return originalURL }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(p)
        comps.path = "/seg"
        comps.queryItems = [URLQueryItem(name: "url", value: originalURL)]
        return comps.url?.absoluteString ?? originalURL
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, _, error in
            guard let self = self, let data = data, error == nil,
                  let reqText = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }

            let lines = reqText.components(separatedBy: "\r\n")
            guard let firstLine = lines.first else {
                conn.cancel()
                return
            }
            let parts = firstLine.components(separatedBy: " ")
            guard parts.count >= 2 else {
                self.sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }

            let method = parts[0].uppercased()
            let pathAndQuery = parts[1]

            // Parse optional Range header from AVPlayer
            var rangeHeader: String?
            for line in lines.dropFirst() {
                if line.lowercased().hasPrefix("range:") {
                    rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    break
                }
            }

            guard let comps = URLComponents(string: "http://127.0.0.1\(pathAndQuery)"),
                  let targetStr = comps.queryItems?.first(where: { $0.name == "url" })?.value,
                  let targetURL = URL(string: targetStr) else {
                self.sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }

            let isSegment = comps.path == "/seg"
            let enableAdBlock = comps.queryItems?.first(where: { $0.name == "adblock" })?.value != "0"

            Task {
                if isSegment {
                    await self.serveBinary(conn: conn, targetURL: targetURL, method: method, rangeHeader: rangeHeader)
                } else {
                    await self.serveM3U8(conn: conn, targetURL: targetURL, method: method, enableAdBlock: enableAdBlock)
                }
            }
        }
    }

    private struct UpstreamResponse {
        let statusCode: Int
        let finalURL: URL
        let contentType: String
        let contentRange: String?
        let body: Data
    }

    /// 快速探测某条 m3u8 线路是否可用（HTTP 200 且返回有效 #EXTM3U），返回 (是否可用, 耗时毫秒)
    func quickProbe(urlString: String) async -> (ok: Bool, latencyMs: Int) {
        guard let url = URL(string: urlString) else { return (false, 9999) }
        let start = Date()
        do {
            let res = try await fetchUpstream(url: url, rangeHeader: nil, timeoutSeconds: 4)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if res.statusCode >= 200 && res.statusCode < 300,
               let text = String(data: res.body.prefix(256), encoding: .utf8),
               text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
                return (true, ms)
            }
            return (false, ms)
        } catch {
            return (false, Int(Date().timeIntervalSince(start) * 1000))
        }
    }

    private func fetchUpstream(url: URL, rangeHeader: String?, timeoutSeconds: Int = 20) async throws -> UpstreamResponse {
        #if os(macOS)
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                var args = [
                    "--noproxy", "*",
                    "-sS", "-L",
                    "--max-time", "\(timeoutSeconds)",
                    "-A", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Safari/537.36",
                    "-D", "-"
                ]
                if let r = rangeHeader {
                    args.append(contentsOf: ["-H", "Range: \(r)"])
                }
                args.append(url.absoluteString)
                proc.arguments = args

                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = Pipe()

                do {
                    try proc.run()
                    let raw = outPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    guard proc.terminationStatus == 0, !raw.isEmpty else {
                        cont.resume(throwing: URLError(.cannotConnectToHost))
                        return
                    }

                    // Parse final HTTP response headers (after any 3xx redirects)
                    let sep = Data("\r\n\r\n".utf8)
                    var offset = 0
                    var lastHeaderStr = ""
                    var finalURL = url
                    while let range = raw.range(of: sep, in: offset..<raw.count) {
                        let hdrData = raw.subdata(in: offset..<range.lowerBound)
                        guard let hdrStr = String(data: hdrData, encoding: .utf8),
                              hdrStr.hasPrefix("HTTP/") else {
                            break
                        }
                        lastHeaderStr = hdrStr
                        for line in hdrStr.components(separatedBy: "\r\n") {
                            if line.lowercased().hasPrefix("location:") {
                                let loc = line.dropFirst(9).trimmingCharacters(in: .whitespaces)
                                if let next = URL(string: loc, relativeTo: finalURL)?.absoluteURL {
                                    finalURL = next
                                }
                            }
                        }
                        offset = range.upperBound
                        // If not a 3xx redirect, stop consuming headers
                        let firstLine = hdrStr.components(separatedBy: "\r\n").first ?? ""
                        let codeStr = firstLine.components(separatedBy: " ").dropFirst().first ?? "200"
                        let code = Int(codeStr) ?? 200
                        if !(300..<400).contains(code) {
                            break
                        }
                    }

                    let body = raw.subdata(in: offset..<raw.count)
                    let lines = lastHeaderStr.components(separatedBy: "\r\n")
                    let codeStr = (lines.first ?? "").components(separatedBy: " ").dropFirst().first ?? "200"
                    let statusCode = Int(codeStr) ?? 200
                    var contentType = "application/octet-stream"
                    var contentRange: String?
                    for line in lines.dropFirst() {
                        let lower = line.lowercased()
                        if lower.hasPrefix("content-type:") {
                            contentType = line.dropFirst(13).trimmingCharacters(in: .whitespaces)
                        } else if lower.hasPrefix("content-range:") {
                            contentRange = line.dropFirst(14).trimmingCharacters(in: .whitespaces)
                        }
                    }

                    cont.resume(returning: UpstreamResponse(
                        statusCode: statusCode,
                        finalURL: finalURL,
                        contentType: contentType,
                        contentRange: contentRange,
                        body: body
                    ))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        #else
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if let r = rangeHeader {
            req.setValue(r, forHTTPHeaderField: "Range")
        }
        let (data, response) = try await directSession.data(for: req)
        let http = response as? HTTPURLResponse
        return UpstreamResponse(
            statusCode: http?.statusCode ?? 200,
            finalURL: response.url ?? url,
            contentType: http?.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream",
            contentRange: http?.value(forHTTPHeaderField: "Content-Range"),
            body: data
        )
        #endif
    }

    private func serveM3U8(conn: NWConnection, targetURL: URL, method: String, enableAdBlock: Bool) async {
        // 许多视频 CDN 会对 HEAD 请求返回 403，因此上游一律使用 GET
        if method == "HEAD" {
            sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: Data(), isHead: true)
            return
        }
        do {
            let upstream = try await fetchUpstream(url: targetURL, rangeHeader: nil)
            let data = upstream.body
            let finalURL = upstream.finalURL

            guard upstream.statusCode >= 200 && upstream.statusCode < 300,
                  let text = String(data: data, encoding: .utf8),
                  text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
                sendResponse(conn: conn, status: "\(upstream.statusCode) OK", contentType: upstream.contentType, body: data)
                return
            }

            let cleaned = cleanAndRewriteM3U8(text, baseURL: finalURL, enableAdBlock: enableAdBlock)
            let body = Data(cleaned.utf8)
            sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: body)
        } catch {
            sendResponse(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data("Upstream error".utf8))
        }
    }

    private func cachedOrFetchSegment(url: URL, rangeHeader: String?) async throws -> UpstreamResponse {
        // Range 请求直接透传，不走整片缓存
        if rangeHeader != nil {
            return try await fetchUpstream(url: url, rangeHeader: rangeHeader)
        }

        let key = url.absoluteString

        // 1. 命中内存缓存：毫秒级返回
        cacheLock.lock()
        if let hit = segmentCache[key] {
            cacheLock.unlock()
            schedulePrefetch(after: key)
            return hit
        }
        // 2. 已有正在进行的预取任务：直接复用，避免重复下载
        if let existing = inFlightTasks[key] {
            cacheLock.unlock()
            schedulePrefetch(after: key)
            return try await existing.value
        }
        let task = Task<UpstreamResponse, Error> {
            try await self.fetchUpstream(url: url, rangeHeader: nil)
        }
        inFlightTasks[key] = task
        cacheLock.unlock()

        schedulePrefetch(after: key)

        do {
            let res = try await task.value
            storeInCache(key: key, res: res)
            return res
        } catch {
            cacheLock.lock()
            inFlightTasks.removeValue(forKey: key)
            cacheLock.unlock()
            throw error
        }
    }

    private func storeInCache(key: String, res: UpstreamResponse) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        inFlightTasks.removeValue(forKey: key)
        guard res.statusCode >= 200 && res.statusCode < 300, !res.body.isEmpty, res.body.count < 16 * 1024 * 1024 else {
            return
        }
        if let old = segmentCache[key] {
            cacheBytes -= old.body.count
            cacheOrder.removeAll { $0 == key }
        }
        segmentCache[key] = res
        cacheOrder.append(key)
        cacheBytes += res.body.count
        while cacheBytes > maxCacheBytes, !cacheOrder.isEmpty {
            let oldest = cacheOrder.removeFirst()
            if let removed = segmentCache.removeValue(forKey: oldest) {
                cacheBytes -= removed.body.count
            }
        }
    }

    private func registerPlaylistSegments(_ urls: [String]) {
        cacheLock.lock()
        playlistSegments = urls
        segmentIndexMap.removeAll(keepingCapacity: true)
        for (i, u) in urls.enumerated() {
            segmentIndexMap[u] = i
        }
        cacheLock.unlock()
        // 拿到播放列表瞬间，立刻 6 路并发预取前 6 个分片
        prefetchURLs(Array(urls.prefix(6)))
    }

    private func schedulePrefetch(after currentURL: String) {
        cacheLock.lock()
        let idx = segmentIndexMap[currentURL]
        let list = playlistSegments
        cacheLock.unlock()
        guard let i = idx else { return }
        let start = i + 1
        let end = min(list.count, start + 6)
        guard start < end else { return }
        prefetchURLs(Array(list[start..<end]))
    }

    private func prefetchURLs(_ urls: [String]) {
        for uStr in urls {
            guard let url = URL(string: uStr) else { continue }
            cacheLock.lock()
            let alreadyHave = segmentCache[uStr] != nil || inFlightTasks[uStr] != nil
            if alreadyHave {
                cacheLock.unlock()
                continue
            }
            let task = Task<UpstreamResponse, Error> {
                try await self.fetchUpstream(url: url, rangeHeader: nil)
            }
            inFlightTasks[uStr] = task
            cacheLock.unlock()

            Task.detached(priority: .utility) { [weak self] in
                guard let self = self else { return }
                do {
                    let res = try await task.value
                    self.storeInCache(key: uStr, res: res)
                } catch {
                    self.cacheLock.lock()
                    self.inFlightTasks.removeValue(forKey: uStr)
                    self.cacheLock.unlock()
                }
            }
        }
    }

    private func serveBinary(conn: NWConnection, targetURL: URL, method: String, rangeHeader: String?) async {
        do {
            let effectiveRange = rangeHeader ?? (method == "HEAD" ? "bytes=0-0" : nil)
            let upstream = try await cachedOrFetchSegment(url: targetURL, rangeHeader: effectiveRange)
            let statusText = upstream.statusCode == 206 ? "206 Partial Content" : "\(upstream.statusCode) OK"
            sendResponse(
                conn: conn,
                status: statusText,
                contentType: upstream.contentType.isEmpty ? "video/mp2t" : upstream.contentType,
                body: method == "HEAD" ? Data() : upstream.body,
                contentRange: upstream.contentRange,
                isHead: method == "HEAD"
            )
        } catch {
            sendResponse(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data())
        }
    }

    private func sendResponse(
        conn: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        contentLengthOverride: Int? = nil,
        contentRange: String? = nil,
        isHead: Bool = false
    ) {
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLengthOverride ?? body.count)",
            "Accept-Ranges: bytes",
            "Access-Control-Allow-Origin: *",
            "Cache-Control: no-cache"
        ]
        if let cr = contentRange {
            headerLines.append("Content-Range: \(cr)")
        }
        headerLines.append("Connection: close")
        headerLines.append("")
        headerLines.append("")

        var payload = Data(headerLines.joined(separator: "\r\n").utf8)
        if !isHead {
            payload.append(body)
        }
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: - Smart M3U8 Ad Filter + Local Direct Rewrite

    private static let adKeywords = ["adjump", "advert", "guanggao", "sponsor", "preroll", "midroll", "/ad/", "/ads/"]

    private func cleanAndRewriteM3U8(_ content: String, baseURL: URL, enableAdBlock: Bool) -> String {
        // Master playlist: rewrite sub-playlist URLs back through our local proxy
        if content.contains("#EXT-X-STREAM-INF") && !content.contains("#EXTINF:") {
            return content.components(separatedBy: .newlines).map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else {
                    return rewriteTagURI(line, baseURL: baseURL, isPlaylist: true, enableAdBlock: enableAdBlock)
                }
                if let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
                   let proxied = proxiedURL(for: resolved.absoluteString, enableAdBlock: enableAdBlock) {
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
                headerLines.append(rewriteTagURI(line, baseURL: baseURL, isPlaylist: false, enableAdBlock: enableAdBlock))
                continue
            }
            if trimmed.hasPrefix("#") {
                pendingLines.append(rewriteTagURI(line, baseURL: baseURL, isPlaylist: false, enableAdBlock: enableAdBlock))
                continue
            }

            // Segment URI line -> resolve and route through local direct /seg proxy
            let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL.absoluteString ?? trimmed
            pendingLines.append(segmentProxyURL(for: resolved))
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

        var sigDur: [String: Double] = [:]
        for sec in sections {
            for seg in sec.segments where !seg.isExplicitAd {
                sigDur[seg.signature, default: 0] += max(seg.duration, 1)
            }
        }
        let dominantSig = sigDur.max(by: { $0.value < $1.value })?.key ?? ""

        var out: [String] = headerLines
        var keptSegmentURLs: [String] = []
        let multiSection = sections.count > 1

        for sec in sections where !sec.segments.isEmpty {
            let totalDur = sec.segments.reduce(0) { $0 + $1.duration }
            let hasDominant = sec.segments.contains(where: { $0.signature == dominantSig })
            if enableAdBlock && multiSection && !dominantSig.isEmpty && !hasDominant && totalDur <= 65 && sec.segments.count <= 25 {
                continue
            }
            let kept = enableAdBlock ? sec.segments.filter { !$0.isExplicitAd } : sec.segments
            if kept.isEmpty { continue }
            if sec.hadDiscontinuity && out.count > headerLines.count {
                out.append("#EXT-X-DISCONTINUITY")
            }
            for seg in kept {
                out.append(contentsOf: seg.lines)
                keptSegmentURLs.append(seg.resolvedURL)
            }
        }
        out.append(contentsOf: footerLines)
        if !keptSegmentURLs.isEmpty {
            registerPlaylistSegments(keptSegmentURLs)
        }
        return out.joined(separator: "\n")
    }

    private func rewriteTagURI(_ line: String, baseURL: URL, isPlaylist: Bool, enableAdBlock: Bool) -> String {
        guard let range = line.range(of: "URI=\""),
              let endQuote = line[range.upperBound...].firstIndex(of: "\"") else {
            return line
        }
        let rawURI = String(line[range.upperBound..<endQuote])
        guard let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL.absoluteString else {
            return line
        }
        let replacement: String
        if isPlaylist, let proxied = proxiedURL(for: resolved, enableAdBlock: enableAdBlock)?.absoluteString {
            replacement = proxied
        } else {
            replacement = segmentProxyURL(for: resolved)
        }
        return line.replacingCharacters(in: range.upperBound..<endQuote, with: replacement)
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

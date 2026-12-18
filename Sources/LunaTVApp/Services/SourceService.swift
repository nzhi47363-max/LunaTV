import Foundation

enum DiscoverCategory: String, CaseIterable, Identifiable {
    case donghua = "国漫 / 动漫"
    case movie = "电影"
    case tv = "剧集"
    case variety = "综艺"

    var id: String { rawValue }

    var keywords: [String] {
        switch self {
        case .donghua: return ["动漫", "动画", "番剧", "国漫"]
        case .movie: return ["电影", "片"]
        case .tv: return ["剧"]
        case .variety: return ["综艺"]
        }
    }
}

private struct MacCMSResponse: Decodable {
    let list: [MacCMSVod]?
}

private struct MacCMSVod: Decodable {
    let vod_id: FlexString?
    let vod_name: String?
    let vod_pic: String?
    let vod_year: String?
    let vod_remarks: String?
    let type_name: String?
    let vod_blurb: String?
    let vod_content: String?
    let vod_play_from: String?
    let vod_play_url: String?
}

private struct FlexString: Decodable {
    let value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            value = s
        } else if let i = try? c.decode(Int.self) {
            value = String(i)
        } else {
            value = UUID().uuidString
        }
    }
}

final class SourceService {
    static let shared = SourceService()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "Accept": "application/json, text/plain, */*"
        ]
        return URLSession(configuration: cfg)
    }()

    func search(query: String, sources: [VideoSource]) async -> [VideoItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sources.isEmpty else { return [] }

        return await withTaskGroup(of: [VideoItem].self) { group in
            for source in sources {
                group.addTask {
                    await self.searchOne(query: trimmed, source: source)
                }
            }
            var all: [VideoItem] = []
            for await batch in group {
                all.append(contentsOf: batch)
            }
            // Prefer exact / closer title matches first, then episode count
            let lower = trimmed.lowercased()
            return all.sorted { a, b in
                let aExact = a.title.lowercased() == lower
                let bExact = b.title.lowercased() == lower
                if aExact != bExact { return aExact }
                let aContains = a.title.lowercased().contains(lower)
                let bContains = b.title.lowercased().contains(lower)
                if aContains != bContains { return aContains }
                return a.episodes.count > b.episodes.count
            }
        }
    }

    func fetchDiscover(category: DiscoverCategory, sources: [VideoSource]) async -> [VideoItem] {
        // Use up to 3 enabled sources (preferring modu for donghua)
        var picked = sources
        if category == .donghua, let moduIdx = picked.firstIndex(where: { $0.key == "modu" }) {
            let modu = picked.remove(at: moduIdx)
            picked.insert(modu, at: 0)
        }
        let targetSources = Array(picked.prefix(3))
        guard !targetSources.isEmpty else { return [] }

        return await withTaskGroup(of: [VideoItem].self) { group in
            for source in targetSources {
                group.addTask {
                    await self.fetchLatest(source: source, category: category)
                }
            }
            var merged: [VideoItem] = []
            var seenTitles = Set<String>()
            for await batch in group {
                for item in batch where !seenTitles.contains(item.title) {
                    seenTitles.insert(item.title)
                    merged.append(item)
                }
            }
            return merged
        }
    }

    private func searchOne(query: String, source: VideoSource) async -> [VideoItem] {
        guard var comps = URLComponents(string: source.api) else { return [] }
        comps.queryItems = [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "wd", value: query)
        ]
        guard let url = comps.url else { return [] }
        return await fetchAndParse(url: url, source: source, filterQuery: query)
    }

    private func fetchLatest(source: VideoSource, category: DiscoverCategory) async -> [VideoItem] {
        guard var comps = URLComponents(string: source.api) else { return [] }
        comps.queryItems = [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "pg", value: "1")
        ]
        guard let url = comps.url else { return [] }
        let items = await fetchAndParse(url: url, source: source, filterQuery: nil)
        let filtered = items.filter { item in
            category.keywords.contains(where: { item.typeName.contains($0) })
        }
        return filtered.isEmpty ? Array(items.prefix(12)) : filtered
    }

    private func fetchAndParse(url: URL, source: VideoSource, filterQuery: String?) async -> [VideoItem] {
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return []
            }
            let decoded = try JSONDecoder().decode(MacCMSResponse.self, from: data)
            let rawList = decoded.list ?? []
            var results: [VideoItem] = []

            for vod in rawList {
                let title = (vod.vod_name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                // Guard against sources that ignore `wd` and dump unrelated items
                if let fq = filterQuery, rawList.count >= 20 {
                    let tokens = fq.lowercased().split(separator: " ")
                    let lowerTitle = title.lowercased()
                    if !tokens.allSatisfy({ lowerTitle.contains($0) }) {
                        continue
                    }
                }
                let episodes = parseEpisodes(playFrom: vod.vod_play_from ?? "", playUrl: vod.vod_play_url ?? "")
                guard !episodes.isEmpty else { continue }

                let rawBlurb = (vod.vod_blurb ?? vod.vod_content ?? "")
                    .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                results.append(VideoItem(
                    vodId: vod.vod_id?.value ?? UUID().uuidString,
                    title: title,
                    poster: vod.vod_pic ?? "",
                    year: vod.vod_year ?? "",
                    remarks: vod.vod_remarks ?? "",
                    typeName: vod.type_name ?? "",
                    blurb: rawBlurb,
                    sourceKey: source.key,
                    sourceName: source.name,
                    episodes: episodes
                ))
            }
            return results
        } catch {
            return []
        }
    }

    private func parseEpisodes(playFrom: String, playUrl: String) -> [Episode] {
        let fromGroups = playFrom.components(separatedBy: "$$$")
        let urlGroups = playUrl.components(separatedBy: "$$$")

        // Pick the group that contains .m3u8 URLs
        var selectedGroup: String?
        for (idx, group) in urlGroups.enumerated() {
            if group.lowercased().contains(".m3u8") {
                if idx < fromGroups.count && fromGroups[idx].lowercased().contains("m3u8") {
                    selectedGroup = group
                    break
                }
                if selectedGroup == nil {
                    selectedGroup = group
                }
            }
        }
        guard let group = selectedGroup else { return [] }

        var episodes: [Episode] = []
        let entries = group.components(separatedBy: "#")
        for (idx, entry) in entries.enumerated() {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.components(separatedBy: "$")
            let rawUrl: String
            let title: String
            if parts.count >= 2 {
                title = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                rawUrl = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                title = "第 \(idx + 1) 集"
                rawUrl = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if rawUrl.lowercased().hasPrefix("http") && rawUrl.lowercased().contains(".m3u8") {
                episodes.append(Episode(title: title.isEmpty ? "第 \(idx + 1) 集" : title, url: rawUrl))
            }
        }
        return episodes
    }
}

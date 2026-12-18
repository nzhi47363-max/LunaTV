import Foundation
import Combine

@MainActor
final class AppStore: ObservableObject {
    @Published var sources: [VideoSource] = VideoSource.defaults {
        didSet { saveSources() }
    }
    @Published var favorites: [VideoItem] = [] {
        didSet { saveFavorites() }
    }
    @Published var history: [WatchRecord] = [] {
        didSet { saveHistory() }
    }
    @Published var searchHistory: [String] = [] {
        didSet { saveSearchHistory() }
    }
    @Published var adBlockEnabled: Bool = true {
        didSet { UserDefaults.standard.set(adBlockEnabled, forKey: "lunatv.adBlockEnabled") }
    }
    @Published var defaultEnhanceMode: EnhanceMode = .balanced {
        didSet { UserDefaults.standard.set(defaultEnhanceMode.rawValue, forKey: "lunatv.defaultEnhanceMode") }
    }

    private let fm = FileManager.default
    private var baseDir: URL {
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LunaTVApp", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        loadAll()
    }

    private func loadAll() {
        if let saved: [VideoSource] = readJSON("sources.json"), !saved.isEmpty {
            sources = saved
        }
        if let favs: [VideoItem] = readJSON("favorites.json") {
            favorites = favs
        }
        if let hist: [WatchRecord] = readJSON("history.json") {
            history = hist
        }
        if let sh: [String] = readJSON("search_history.json") {
            searchHistory = sh
        }
        if UserDefaults.standard.object(forKey: "lunatv.adBlockEnabled") != nil {
            adBlockEnabled = UserDefaults.standard.bool(forKey: "lunatv.adBlockEnabled")
        }
        if let raw = UserDefaults.standard.string(forKey: "lunatv.defaultEnhanceMode"),
           let mode = EnhanceMode(rawValue: raw) {
            defaultEnhanceMode = mode
        }
    }

    private func readJSON<T: Decodable>(_ filename: String) -> T? {
        let url = baseDir.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func writeJSON<T: Encodable>(_ value: T, to filename: String) {
        let url = baseDir.appendingPathComponent(filename)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func saveSources() { writeJSON(sources, to: "sources.json") }
    private func saveFavorites() { writeJSON(favorites, to: "favorites.json") }
    private func saveHistory() { writeJSON(history, to: "history.json") }
    private func saveSearchHistory() { writeJSON(searchHistory, to: "search_history.json") }

    var enabledSources: [VideoSource] {
        sources.filter { $0.enabled }
    }

    func isFavorite(_ item: VideoItem) -> Bool {
        favorites.contains(where: { $0.id == item.id || $0.title == item.title })
    }

    func toggleFavorite(_ item: VideoItem) {
        if let idx = favorites.firstIndex(where: { $0.id == item.id || $0.title == item.title }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(item, at: 0)
        }
    }

    func recordProgress(item: VideoItem, episodeIndex: Int, position: Double, duration: Double) {
        history.removeAll(where: { $0.item.title == item.title })
        let rec = WatchRecord(
            item: item,
            episodeIndex: episodeIndex,
            positionSeconds: position,
            durationSeconds: duration,
            updatedAt: Date()
        )
        history.insert(rec, at: 0)
        if history.count > 100 {
            history = Array(history.prefix(100))
        }
    }

    func savedRecord(for title: String) -> WatchRecord? {
        history.first(where: { $0.item.title == title })
    }

    func addSearchKeyword(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchHistory.removeAll(where: { $0 == q })
        searchHistory.insert(q, at: 0)
        if searchHistory.count > 20 {
            searchHistory = Array(searchHistory.prefix(20))
        }
    }

    func addSource(name: String, api: String) {
        let cleanApi = api.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let key = "custom_\(Int(Date().timeIntervalSince1970))"
        sources.append(VideoSource(key: key, name: name.trimmingCharacters(in: .whitespacesAndNewlines), api: cleanApi, enabled: true))
    }

    func resetDefaultSources() {
        sources = VideoSource.defaults
    }
}

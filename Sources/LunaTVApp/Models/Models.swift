import Foundation

struct VideoSource: Identifiable, Codable, Hashable {
    var id: String { key }
    var key: String
    var name: String
    var api: String
    var enabled: Bool

    static let defaults: [VideoSource] = [
        VideoSource(key: "jisu", name: "极速资源", api: "https://jszyapi.com/api.php/provide/vod", enabled: true),
        VideoSource(key: "guangsu", name: "光速资源", api: "https://api.guangsuapi.com/api.php/provide/vod", enabled: true),
        VideoSource(key: "ffzy", name: "非凡资源", api: "https://cj.ffzyapi.com/api.php/provide/vod", enabled: true),
        VideoSource(key: "modu", name: "魔都动漫", api: "https://www.mdzyapi.com/api.php/provide/vod", enabled: true),
        VideoSource(key: "ruyi", name: "如意资源", api: "https://cj.rycjapi.com/api.php/provide/vod", enabled: true),
        VideoSource(key: "dyttzy", name: "电影天堂", api: "https://caiji.dyttzyapi.com/api.php/provide/vod", enabled: true),
        VideoSource(key: "hongniu", name: "红牛资源", api: "https://www.hongniuzy2.com/api.php/provide/vod", enabled: false),
        VideoSource(key: "ikun", name: "iKun资源", api: "https://ikunzyapi.com/api.php/provide/vod", enabled: false),
        VideoSource(key: "liangzi", name: "量子资源", api: "https://cj.lziapi.com/api.php/provide/vod", enabled: false),
        VideoSource(key: "baofeng", name: "暴风资源", api: "https://bfzyapi.com/api.php/provide/vod", enabled: false)
    ]
}

struct Episode: Identifiable, Codable, Hashable {
    var id: String { "\(title)-\(url)" }
    let title: String
    let url: String
}

struct VideoItem: Identifiable, Codable, Hashable {
    var id: String { "\(sourceKey)-\(vodId)" }
    let vodId: String
    let title: String
    let poster: String
    let year: String
    let remarks: String
    let typeName: String
    let blurb: String
    let sourceKey: String
    let sourceName: String
    let episodes: [Episode]
}

struct WatchRecord: Identifiable, Codable, Hashable {
    var id: String { item.id }
    let item: VideoItem
    var episodeIndex: Int
    var positionSeconds: Double
    var durationSeconds: Double
    var updatedAt: Date
}

enum EnhanceMode: String, CaseIterable, Codable, Identifiable {
    case off = "off"
    case balanced = "balanced"
    case strong = "strong"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "原生"
        case .balanced: return "AI 均衡"
        case .strong: return "AI 强力"
        }
    }
}

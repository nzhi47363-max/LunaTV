package com.lunatv.android.model

data class VideoSource(
    val key: String,
    val name: String,
    val api: String,
    val enabled: Boolean = true
) {
    companion object {
        val defaults = listOf(
            VideoSource("modu", "魔都动漫", "https://www.mdzyapi.com/api.php/provide/vod", true),
            VideoSource("dyttzy", "电影天堂", "https://caiji.dyttzyapi.com/api.php/provide/vod", true),
            VideoSource("guangsu", "光速资源", "https://api.guangsuapi.com/api.php/provide/vod", true),
            VideoSource("ruyi", "如意资源", "https://cj.rycjapi.com/api.php/provide/vod", true),
            VideoSource("jisu", "极速资源", "https://jszyapi.com/api.php/provide/vod", true),
            VideoSource("ffzy", "非凡资源", "https://cj.ffzyapi.com/api.php/provide/vod", true),
            VideoSource("hongniu", "红牛资源", "https://www.hongniuzy2.com/api.php/provide/vod", true),
            VideoSource("ikun", "iKun资源", "https://ikunzyapi.com/api.php/provide/vod", true),
            VideoSource("liangzi", "量子资源", "https://cj.lziapi.com/api.php/provide/vod", false),
            VideoSource("baofeng", "暴风资源", "https://bfzyapi.com/api.php/provide/vod", false)
        )
    }
}

data class Episode(
    val title: String,
    val url: String
)

data class VideoItem(
    val vodId: String,
    val title: String,
    val poster: String,
    val year: String,
    val remarks: String,
    val typeName: String,
    val blurb: String,
    val sourceKey: String,
    val sourceName: String,
    val episodes: List<Episode>
) {
    val id: String get() = "$sourceKey-$vodId"
}

data class WatchRecord(
    val item: VideoItem,
    val episodeIndex: Int,
    val positionMs: Long,
    val durationMs: Long,
    val updatedAt: Long
)

enum class EnhanceMode(val label: String) {
    OFF("原生"),
    BALANCED("AI 均衡"),
    STRONG("AI 强力")
}

enum class DiscoverCategory(val label: String, val keywords: List<String>) {
    DONGHUA("国漫/动漫", listOf("动漫", "动画", "番剧", "国漫")),
    MOVIE("电影", listOf("电影", "片")),
    TV("剧集", listOf("剧")),
    VARIETY("综艺", listOf("综艺"))
}

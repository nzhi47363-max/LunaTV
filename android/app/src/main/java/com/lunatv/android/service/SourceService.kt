package com.lunatv.android.service

import com.lunatv.android.model.DiscoverCategory
import com.lunatv.android.model.Episode
import com.lunatv.android.model.VideoItem
import com.lunatv.android.model.VideoSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

object SourceService {
    private const val UA =
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Mobile Safari/537.36"

    suspend fun search(query: String, sources: List<VideoSource>): List<VideoItem> = coroutineScope {
        val trimmed = query.trim()
        if (trimmed.isEmpty() || sources.isEmpty()) return@coroutineScope emptyList()

        val all = sources.map { src ->
            async(Dispatchers.IO) { searchOne(trimmed, src) }
        }.awaitAll().flatten()

        val lower = trimmed.lowercase()
        all.sortedWith(
            compareByDescending<VideoItem> { it.title.lowercase() == lower }
                .thenByDescending { it.title.lowercase().contains(lower) }
                .thenByDescending { it.episodes.size }
        )
    }

    suspend fun fetchDiscover(category: DiscoverCategory, sources: List<VideoSource>): List<VideoItem> = coroutineScope {
        if (sources.isEmpty()) return@coroutineScope emptyList()
        val ordered = sources.toMutableList()
        if (category == DiscoverCategory.DONGHUA) {
            val idx = ordered.indexOfFirst { it.key == "modu" }
            if (idx > 0) {
                val modu = ordered.removeAt(idx)
                ordered.add(0, modu)
            }
        }
        val picked = ordered.take(3)
        val batches = picked.map { src ->
            async(Dispatchers.IO) { fetchLatest(src, category) }
        }.awaitAll()

        val seen = HashSet<String>()
        val merged = mutableListOf<VideoItem>()
        for (batch in batches) {
            for (item in batch) {
                if (seen.add(item.title)) merged.add(item)
            }
        }
        merged
    }

    private fun searchOne(query: String, source: VideoSource): List<VideoItem> {
        val enc = URLEncoder.encode(query, "UTF-8")
        val url = "${source.api}?ac=videolist&wd=$enc"
        return fetchAndParse(url, source, filterQuery = query)
    }

    private fun fetchLatest(source: VideoSource, category: DiscoverCategory): List<VideoItem> {
        val url = "${source.api}?ac=videolist&pg=1"
        val items = fetchAndParse(url, source, filterQuery = null)
        val filtered = items.filter { item ->
            category.keywords.any { kw -> item.typeName.contains(kw) }
        }
        return if (filtered.isNotEmpty()) filtered else items.take(12)
    }

    private fun fetchAndParse(urlStr: String, source: VideoSource, filterQuery: String?): List<VideoItem> {
        return runCatching {
            val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 9000
                readTimeout = 12000
                setRequestProperty("User-Agent", UA)
                setRequestProperty("Accept", "application/json, text/plain, */*")
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                conn.disconnect()
                return emptyList()
            }
            val body = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            conn.disconnect()

            val root = JSONObject(body)
            val arr = root.optJSONArray("list") ?: return emptyList()
            val results = mutableListOf<VideoItem>()
            val tokens = filterQuery?.lowercase()?.split(" ")?.filter { it.isNotBlank() }.orEmpty()

            for (i in 0 until arr.length()) {
                val vod = arr.optJSONObject(i) ?: continue
                val title = vod.optString("vod_name").trim()
                if (title.isEmpty()) continue
                if (tokens.isNotEmpty() && arr.length() >= 20) {
                    val lt = title.lowercase()
                    if (!tokens.all { lt.contains(it) }) continue
                }
                val episodes = parseEpisodes(
                    vod.optString("vod_play_from"),
                    vod.optString("vod_play_url")
                )
                if (episodes.isEmpty()) continue

                val rawBlurb = (vod.optString("vod_blurb").ifBlank { vod.optString("vod_content") })
                    .replace(Regex("<[^>]+>"), "")
                    .trim()

                results.add(
                    VideoItem(
                        vodId = vod.optString("vod_id", "$i"),
                        title = title,
                        poster = vod.optString("vod_pic"),
                        year = vod.optString("vod_year"),
                        remarks = vod.optString("vod_remarks"),
                        typeName = vod.optString("type_name"),
                        blurb = rawBlurb,
                        sourceKey = source.key,
                        sourceName = source.name,
                        episodes = episodes
                    )
                )
            }
            results
        }.getOrDefault(emptyList())
    }

    private fun parseEpisodes(playFrom: String, playUrl: String): List<Episode> {
        val fromGroups = playFrom.split("$$$")
        val urlGroups = playUrl.split("$$$")

        var selected: String? = null
        for (i in urlGroups.indices) {
            val g = urlGroups[i]
            if (g.contains(".m3u8", ignoreCase = true)) {
                if (i < fromGroups.size && fromGroups[i].contains("m3u8", ignoreCase = true)) {
                    selected = g
                    break
                }
                if (selected == null) selected = g
            }
        }
        val group = selected ?: return emptyList()

        val list = mutableListOf<Episode>()
        val entries = group.split("#")
        for ((idx, entry) in entries.withIndex()) {
            val trimmed = entry.trim()
            if (trimmed.isEmpty()) continue
            val parts = trimmed.split("$")
            val title: String
            val url: String
            if (parts.size >= 2) {
                title = parts[0].trim().ifEmpty { "第 ${idx + 1} 集" }
                url = parts[1].trim()
            } else {
                title = "第 ${idx + 1} 集"
                url = parts[0].trim()
            }
            if (url.startsWith("http", ignoreCase = true) && url.contains(".m3u8", ignoreCase = true)) {
                list.add(Episode(title, url))
            }
        }
        return list
    }
}

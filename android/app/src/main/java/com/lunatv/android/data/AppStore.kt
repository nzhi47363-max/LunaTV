package com.lunatv.android.data

import android.content.Context
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import com.lunatv.android.model.EnhanceMode
import com.lunatv.android.model.Episode
import com.lunatv.android.model.VideoItem
import com.lunatv.android.model.VideoSource
import com.lunatv.android.model.WatchRecord
import org.json.JSONArray
import org.json.JSONObject

class AppStore(context: Context) {
    private val prefs = context.getSharedPreferences("lunatv_store", Context.MODE_PRIVATE)

    val sources = mutableStateListOf<VideoSource>()
    val favorites = mutableStateListOf<VideoItem>()
    val history = mutableStateListOf<WatchRecord>()
    val searchHistory = mutableStateListOf<String>()
    val adBlockEnabled = mutableStateOf(true)
    val defaultEnhanceMode = mutableStateOf(EnhanceMode.BALANCED)

    init {
        loadAll()
    }

    val enabledSources: List<VideoSource>
        get() = sources.filter { it.enabled }

    fun toggleSource(key: String, enabled: Boolean) {
        val idx = sources.indexOfFirst { it.key == key }
        if (idx >= 0) {
            sources[idx] = sources[idx].copy(enabled = enabled)
            saveSources()
        }
    }

    fun addSource(name: String, api: String) {
        val cleanApi = api.trim().trimEnd('/')
        val key = "custom_${System.currentTimeMillis()}"
        sources.add(VideoSource(key, name.trim(), cleanApi, true))
        saveSources()
    }

    fun removeSource(key: String) {
        sources.removeAll { it.key == key }
        saveSources()
    }

    fun resetDefaultSources() {
        sources.clear()
        sources.addAll(VideoSource.defaults)
        saveSources()
    }

    fun setAdBlock(enabled: Boolean) {
        adBlockEnabled.value = enabled
        prefs.edit().putBoolean("ad_block", enabled).apply()
    }

    fun setDefaultEnhance(mode: EnhanceMode) {
        defaultEnhanceMode.value = mode
        prefs.edit().putString("enhance_mode", mode.name).apply()
    }

    fun isFavorite(item: VideoItem): Boolean =
        favorites.any { it.id == item.id || it.title == item.title }

    fun toggleFavorite(item: VideoItem) {
        val idx = favorites.indexOfFirst { it.id == item.id || it.title == item.title }
        if (idx >= 0) {
            favorites.removeAt(idx)
        } else {
            favorites.add(0, item)
        }
        saveFavorites()
    }

    fun recordProgress(item: VideoItem, episodeIndex: Int, positionMs: Long, durationMs: Long) {
        if (positionMs < 2000L) return
        history.removeAll { it.item.title == item.title }
        history.add(0, WatchRecord(item, episodeIndex, positionMs, durationMs, System.currentTimeMillis()))
        while (history.size > 100) history.removeAt(history.lastIndex)
        saveHistory()
    }

    fun savedRecord(title: String): WatchRecord? =
        history.firstOrNull { it.item.title == title }

    fun addSearchKeyword(query: String) {
        val q = query.trim()
        if (q.isEmpty()) return
        searchHistory.removeAll { it == q }
        searchHistory.add(0, q)
        while (searchHistory.size > 20) searchHistory.removeAt(searchHistory.lastIndex)
        saveSearchHistory()
    }

    fun clearSearchHistory() {
        searchHistory.clear()
        saveSearchHistory()
    }

    private fun loadAll() {
        adBlockEnabled.value = prefs.getBoolean("ad_block", true)
        val modeName = prefs.getString("enhance_mode", EnhanceMode.BALANCED.name)
        defaultEnhanceMode.value = runCatching { EnhanceMode.valueOf(modeName ?: "BALANCED") }
            .getOrDefault(EnhanceMode.BALANCED)

        val srcJson = prefs.getString("sources", null)
        if (srcJson != null) {
            runCatching {
                val arr = JSONArray(srcJson)
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    sources.add(VideoSource(o.getString("key"), o.getString("name"), o.getString("api"), o.optBoolean("enabled", true)))
                }
            }
        }
        if (sources.isEmpty()) {
            sources.addAll(VideoSource.defaults)
        }

        prefs.getString("favorites", null)?.let { json ->
            runCatching {
                val arr = JSONArray(json)
                for (i in 0 until arr.length()) favorites.add(decodeItem(arr.getJSONObject(i)))
            }
        }

        prefs.getString("history", null)?.let { json ->
            runCatching {
                val arr = JSONArray(json)
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    history.add(
                        WatchRecord(
                            item = decodeItem(o.getJSONObject("item")),
                            episodeIndex = o.optInt("episodeIndex", 0),
                            positionMs = o.optLong("positionMs", 0L),
                            durationMs = o.optLong("durationMs", 0L),
                            updatedAt = o.optLong("updatedAt", 0L)
                        )
                    )
                }
            }
        }

        prefs.getString("search_history", null)?.let { json ->
            runCatching {
                val arr = JSONArray(json)
                for (i in 0 until arr.length()) searchHistory.add(arr.getString(i))
            }
        }
    }

    private fun saveSources() {
        val arr = JSONArray()
        sources.forEach { s ->
            arr.put(JSONObject().apply {
                put("key", s.key)
                put("name", s.name)
                put("api", s.api)
                put("enabled", s.enabled)
            })
        }
        prefs.edit().putString("sources", arr.toString()).apply()
    }

    private fun saveFavorites() {
        val arr = JSONArray()
        favorites.forEach { arr.put(encodeItem(it)) }
        prefs.edit().putString("favorites", arr.toString()).apply()
    }

    private fun saveHistory() {
        val arr = JSONArray()
        history.forEach { r ->
            arr.put(JSONObject().apply {
                put("item", encodeItem(r.item))
                put("episodeIndex", r.episodeIndex)
                put("positionMs", r.positionMs)
                put("durationMs", r.durationMs)
                put("updatedAt", r.updatedAt)
            })
        }
        prefs.edit().putString("history", arr.toString()).apply()
    }

    private fun saveSearchHistory() {
        val arr = JSONArray()
        searchHistory.forEach { arr.put(it) }
        prefs.edit().putString("search_history", arr.toString()).apply()
    }

    private fun encodeItem(item: VideoItem): JSONObject = JSONObject().apply {
        put("vodId", item.vodId)
        put("title", item.title)
        put("poster", item.poster)
        put("year", item.year)
        put("remarks", item.remarks)
        put("typeName", item.typeName)
        put("blurb", item.blurb)
        put("sourceKey", item.sourceKey)
        put("sourceName", item.sourceName)
        val eps = JSONArray()
        item.episodes.forEach { e ->
            eps.put(JSONObject().apply {
                put("title", e.title)
                put("url", e.url)
            })
        }
        put("episodes", eps)
    }

    private fun decodeItem(o: JSONObject): VideoItem {
        val eps = mutableListOf<Episode>()
        val arr = o.optJSONArray("episodes") ?: JSONArray()
        for (i in 0 until arr.length()) {
            val e = arr.getJSONObject(i)
            eps.add(Episode(e.optString("title"), e.optString("url")))
        }
        return VideoItem(
            vodId = o.optString("vodId"),
            title = o.optString("title"),
            poster = o.optString("poster"),
            year = o.optString("year"),
            remarks = o.optString("remarks"),
            typeName = o.optString("typeName"),
            blurb = o.optString("blurb"),
            sourceKey = o.optString("sourceKey"),
            sourceName = o.optString("sourceName"),
            episodes = eps
        )
    }
}

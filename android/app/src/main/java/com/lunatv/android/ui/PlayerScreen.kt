package com.lunatv.android.ui

import android.app.Activity
import android.content.pm.ActivityInfo
import androidx.annotation.OptIn
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.FullscreenExit
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import com.lunatv.android.data.AppStore
import com.lunatv.android.model.EnhanceMode
import com.lunatv.android.model.VideoItem
import com.lunatv.android.player.AiEnhanceGlEffect
import com.lunatv.android.service.AdBlockProxy
import com.lunatv.android.service.SourceService
import kotlinx.coroutines.delay

@OptIn(UnstableApi::class)
@Composable
fun PlayerScreen(
    initialItem: VideoItem,
    initialEpisodeIndex: Int?,
    store: AppStore,
    onBack: () -> Unit
) {
    val context = LocalContext.current
    val activity = context as? Activity

    var currentItem by remember { mutableStateOf(initialItem) }
    var currentEpisodeIndex by remember {
        mutableStateOf(
            initialEpisodeIndex
                ?: store.savedRecord(initialItem.title)?.episodeIndex?.coerceIn(
                    0,
                    (initialItem.episodes.size - 1).coerceAtLeast(0)
                )
                ?: 0
        )
    }
    var enhanceMode by remember { mutableStateOf(store.defaultEnhanceMode.value) }
    var adBlockOn by remember { mutableStateOf(store.adBlockEnabled.value) }
    var isFullscreen by remember { mutableStateOf(false) }
    var altSources by remember { mutableStateOf<List<VideoItem>>(emptyList()) }
    var loadingSources by remember { mutableStateOf(false) }

    val exoPlayer = remember {
        ExoPlayer.Builder(context).build().apply {
            playWhenReady = true
        }
    }

    // Apply OpenGL GPU AI enhancement effect when mode changes
    LaunchedEffect(enhanceMode) {
        if (enhanceMode == EnhanceMode.OFF) {
            exoPlayer.setVideoEffects(emptyList())
        } else {
            exoPlayer.setVideoEffects(listOf(AiEnhanceGlEffect(enhanceMode)))
        }
    }

    // Load episode when item / episode / adBlock changes
    LaunchedEffect(currentItem.id, currentEpisodeIndex, adBlockOn) {
        val ep = currentItem.episodes.getOrNull(currentEpisodeIndex) ?: return@LaunchedEffect
        val playUrl = AdBlockProxy.proxiedUrl(ep.url, adBlockOn)
        val resumePos = if (currentItem.id == initialItem.id && initialEpisodeIndex == null) {
            store.savedRecord(currentItem.title)?.takeIf { it.episodeIndex == currentEpisodeIndex }?.positionMs ?: 0L
        } else 0L

        exoPlayer.setMediaItem(MediaItem.fromUri(playUrl))
        exoPlayer.prepare()
        if (resumePos > 2000L) {
            exoPlayer.seekTo(resumePos)
        }
        exoPlayer.playWhenReady = true
    }

    // Search alternative sources concurrently
    LaunchedEffect(initialItem.title) {
        loadingSources = true
        val found = SourceService.search(initialItem.title, store.enabledSources)
        altSources = found.filter {
            it.title.contains(initialItem.title, ignoreCase = true) ||
                initialItem.title.contains(it.title, ignoreCase = true)
        }
        loadingSources = false
    }

    // Periodically save playback progress
    LaunchedEffect(currentItem.id, currentEpisodeIndex) {
        while (true) {
            delay(5000)
            val pos = exoPlayer.currentPosition
            val dur = exoPlayer.duration.coerceAtLeast(0L)
            if (pos > 2000L) {
                store.recordProgress(currentItem, currentEpisodeIndex, pos, dur)
            }
        }
    }

    // Handle fullscreen orientation
    DisposableEffect(isFullscreen) {
        if (isFullscreen) {
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        } else {
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
        onDispose { }
    }

    DisposableEffect(Unit) {
        onDispose {
            val pos = exoPlayer.currentPosition
            val dur = exoPlayer.duration.coerceAtLeast(0L)
            if (pos > 2000L) {
                store.recordProgress(currentItem, currentEpisodeIndex, pos, dur)
            }
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            exoPlayer.release()
        }
    }

    if (isFullscreen) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black)
        ) {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        player = exoPlayer
                        useController = true
                    }
                },
                modifier = Modifier.fillMaxSize()
            )
            IconButton(
                onClick = { isFullscreen = false },
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(16.dp)
            ) {
                Icon(Icons.Default.FullscreenExit, contentDescription = "退出全屏", tint = Color.White)
            }
        }
        return
    }

    val isFav = store.isFavorite(currentItem)
    val emerald = Color(0xFF22C55E)

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
    ) {
        // Top bar
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .statusBarsPadding()
                .padding(horizontal = 8.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
            }
            Text(
                text = currentItem.title,
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            IconButton(onClick = { store.toggleFavorite(currentItem) }) {
                Icon(
                    imageVector = if (isFav) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                    contentDescription = "收藏",
                    tint = if (isFav) Color.Red else MaterialTheme.colorScheme.onSurface
                )
            }
        }

        // Video Player
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(16f / 9f)
                .background(Color.Black)
        ) {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        player = exoPlayer
                        useController = true
                    }
                },
                modifier = Modifier.fillMaxSize()
            )
            IconButton(
                onClick = { isFullscreen = true },
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(6.dp)
            ) {
                Icon(Icons.Default.Fullscreen, contentDescription = "全屏", tint = Color.White)
            }
        }

        // Scrollable controls, sources, episodes
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // AI Enhance + AdBlock row
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("AI画质", style = MaterialTheme.typography.labelLarge)
                    EnhanceMode.entries.forEach { mode ->
                        val selected = enhanceMode == mode
                        FilterChip(
                            selected = selected,
                            onClick = { enhanceMode = mode },
                            label = { Text(mode.label, style = MaterialTheme.typography.labelSmall) }
                        )
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text("智能 m3u8 去广告", style = MaterialTheme.typography.bodyMedium)
                Switch(checked = adBlockOn, onCheckedChange = { adBlockOn = it })
            }

            // Sources
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("播放源", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                    if (loadingSources) {
                        CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
                    }
                }
                val allSources = remember(currentItem, altSources) {
                    listOf(currentItem) + altSources.filter { it.id != currentItem.id }
                }
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    allSources.forEach { src ->
                        val selected = src.id == currentItem.id
                        Column(
                            modifier = Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .background(if (selected) emerald else MaterialTheme.colorScheme.surfaceVariant)
                                .clickable {
                                    if (!selected) {
                                        currentItem = src
                                        currentEpisodeIndex = currentEpisodeIndex.coerceIn(
                                            0,
                                            (src.episodes.size - 1).coerceAtLeast(0)
                                        )
                                    }
                                }
                                .padding(horizontal = 12.dp, vertical = 8.dp)
                        ) {
                            Text(
                                text = src.sourceName,
                                color = if (selected) Color.White else MaterialTheme.colorScheme.onSurface,
                                style = MaterialTheme.typography.labelMedium,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = "${src.episodes.size} 集",
                                color = if (selected) Color.White.copy(alpha = 0.85f) else MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.labelSmall
                            )
                        }
                    }
                }
            }

            // Episodes
            Text(
                text = "选集（共 ${currentItem.episodes.size} 集）",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.Bold
            )

            val rows = ((currentItem.episodes.size + 3) / 4).coerceAtLeast(1)
            val gridHeight = (rows * 46).coerceAtMost(320).dp
            LazyVerticalGrid(
                columns = GridCells.Fixed(4),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(gridHeight),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                itemsIndexed(currentItem.episodes) { idx, ep ->
                    val selected = idx == currentEpisodeIndex
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (selected) emerald else MaterialTheme.colorScheme.surfaceVariant)
                            .clickable { currentEpisodeIndex = idx }
                            .padding(vertical = 10.dp, horizontal = 4.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = ep.title,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            color = if (selected) Color.White else MaterialTheme.colorScheme.onSurface,
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal
                        )
                    }
                }
            }

            if (currentItem.blurb.isNotBlank()) {
                Text("简介", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                Text(
                    text = currentItem.blurb,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

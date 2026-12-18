import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        NavigationStack {
            List {
                Section("继续观看") {
                    if store.history.isEmpty {
                        Text("暂无播放记录")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.history) { rec in
                            NavigationLink {
                                PlayerView(item: rec.item, initialEpisodeIndex: rec.episodeIndex)
                            } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: URL(string: rec.item.poster)) { phase in
                                        if case .success(let img) = phase {
                                            img.resizable().scaledToFill()
                                        } else {
                                            Color.secondary.opacity(0.2)
                                        }
                                    }
                                    .frame(width: 48, height: 66)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 6))

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(rec.item.title)
                                            .font(.headline)
                                            .lineLimit(1)
                                        let epTitle = rec.episodeIndex < rec.item.episodes.count
                                            ? rec.item.episodes[rec.episodeIndex].title
                                            : "第 \(rec.episodeIndex + 1) 集"
                                        Text("\(rec.item.sourceName) · \(epTitle)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if rec.durationSeconds > 0 {
                                            let pct = Int((rec.positionSeconds / rec.durationSeconds) * 100)
                                            Text("已看 \(min(100, max(0, pct)))%")
                                                .font(.caption2)
                                                .foregroundStyle(.green)
                                        }
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            store.history.remove(atOffsets: offsets)
                        }
                    }
                }

                Section("我的收藏") {
                    if store.favorites.isEmpty {
                        Text("暂无收藏，在播放页点击爱心即可收藏")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.favorites) { item in
                            NavigationLink {
                                PlayerView(item: item)
                            } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: URL(string: item.poster)) { phase in
                                        if case .success(let img) = phase {
                                            img.resizable().scaledToFill()
                                        } else {
                                            Color.secondary.opacity(0.2)
                                        }
                                    }
                                    .frame(width: 48, height: 66)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 6))

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title)
                                            .font(.headline)
                                        Text("\(item.sourceName) · 共 \(item.episodes.count) 集")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            store.favorites.remove(atOffsets: offsets)
                        }
                    }
                }
            }
            .navigationTitle("片库")
        }
    }
}

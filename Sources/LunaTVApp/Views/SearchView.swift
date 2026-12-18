import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var store: AppStore
    @State private var query = ""
    @State private var results: [VideoItem] = []
    @State private var searching = false
    @State private var hasSearched = false

    private let columns = [GridItem(.adaptive(minimum: 130, maximum: 175), spacing: 14)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索动漫、电影、剧集（如：沧元图、剑来）", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit { runSearch() }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            results = []
                            hasSearched = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Button("搜索") { runSearch() }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .padding()

                if searching {
                    Spacer()
                    ProgressView("正在并发搜索 \(store.enabledSources.count) 个采集源...")
                    Spacer()
                } else if !hasSearched {
                    if !store.searchHistory.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("最近搜索")
                                    .font(.headline)
                                Spacer()
                                Button("清空") { store.searchHistory.removeAll() }
                                    .font(.caption)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(store.searchHistory, id: \.self) { kw in
                                        Button(kw) {
                                            query = kw
                                            runSearch()
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal)
                    }
                    Spacer()
                } else if results.isEmpty {
                    Spacer()
                    Text("未找到相关结果，请检查片名是否准确")
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(results) { item in
                                NavigationLink(value: item) {
                                    PosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 24)
                    }
                }
            }
            .navigationTitle("搜索")
            .navigationDestination(for: VideoItem.self) { item in
                PlayerView(item: item)
            }
        }
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        store.addSearchKeyword(q)
        searching = true
        hasSearched = true
        let enabled = store.enabledSources
        Task {
            let found = await SourceService.shared.search(query: q, sources: enabled)
            await MainActor.run {
                results = found
                searching = false
            }
        }
    }
}

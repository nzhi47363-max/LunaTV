import SwiftUI

struct DiscoverView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedCategory: DiscoverCategory = .donghua
    @State private var items: [VideoItem] = []
    @State private var loading = false

    private let columns = [GridItem(.adaptive(minimum: 130, maximum: 175), spacing: 14)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("分类", selection: $selectedCategory) {
                    ForEach(DiscoverCategory.allCases) { cat in
                        Text(cat.rawValue).tag(cat)
                    }
                }
                .pickerStyle(.segmented)
                .padding()

                if loading && items.isEmpty {
                    Spacer()
                    ProgressView("正在加载最新片源...")
                    Spacer()
                } else if items.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "tv.slash")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("暂无内容，请检查网络或设置中的采集源")
                            .foregroundStyle(.secondary)
                        Button("重新加载") { loadCategory() }
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(items) { item in
                                NavigationLink(value: item) {
                                    PosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 24)
                    }
                    .refreshable {
                        await loadCategoryAsync()
                    }
                }
            }
            .navigationTitle("发现")
            .navigationDestination(for: VideoItem.self) { item in
                PlayerView(item: item)
            }
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        loadCategory()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if items.isEmpty {
                    loadCategory()
                }
            }
            .onChange(of: selectedCategory) { _ in
                loadCategory()
            }
        }
    }

    private func loadCategory() {
        Task { await loadCategoryAsync() }
    }

    private func loadCategoryAsync() async {
        loading = true
        let fetched = await SourceService.shared.fetchDiscover(
            category: selectedCategory,
            sources: store.enabledSources
        )
        await MainActor.run {
            items = fetched
            loading = false
        }
    }
}

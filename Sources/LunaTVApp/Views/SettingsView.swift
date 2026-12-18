import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var newName = ""
    @State private var newApi = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("播放与画质") {
                    Picker("默认 AI 画质增强", selection: $store.defaultEnhanceMode) {
                        ForEach(EnhanceMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    Toggle("默认开启 m3u8 智能去广告", isOn: $store.adBlockEnabled)
                }

                Section("采集源管理（已启用 \(store.enabledSources.count) / \(store.sources.count)）") {
                    ForEach($store.sources) { $source in
                        Toggle(isOn: $source.enabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name)
                                    .font(.body)
                                Text(source.api)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .onDelete { offsets in
                        store.sources.remove(atOffsets: offsets)
                    }

                    Button("恢复默认采集源") {
                        store.resetDefaultSources()
                    }
                }

                Section("添加自定义苹果 CMS 采集源") {
                    TextField("源名称（如：某某资源）", text: $newName)
                    TextField("API 地址（https://.../api.php/provide/vod）", text: $newApi)
                    Button("添加采集源") {
                        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty,
                              newApi.lowercased().hasPrefix("http") else { return }
                        store.addSource(name: newName, api: newApi)
                        newName = ""
                        newApi = ""
                    }
                    .disabled(newName.isEmpty || !newApi.lowercased().hasPrefix("http"))
                }
            }
            .formStyle(.grouped)
            .navigationTitle("设置")
        }
    }
}

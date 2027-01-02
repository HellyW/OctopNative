import SwiftUI

struct GlobalSearchView: View {
    @EnvironmentObject private var session: AppSession
    @State private var query = ""
    @State private var localResults: [ThreadSummary] = []
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: Theme.spacingS) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.textTertiary)
                    TextField("搜索消息、专家、会话…", text: $query)
                        .textInputAutocapitalization(.never)
                        .onChange(of: query) { _, newValue in
                            scheduleSearch(newValue)
                        }
                }
                .padding(Theme.spacingS)
                .background(Theme.settingsCard, in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
                .padding(.horizontal, Theme.screenMargin)
                .padding(.vertical, Theme.spacingS)

                if isSearching {
                    ProgressView().padding()
                } else if localResults.isEmpty && !query.isEmpty {
                    EmptyStateView(title: "无结果", systemImage: "magnifyingglass", message: "未找到匹配的缓存内容。")
                } else {
                    List(localResults) { thread in
                        HStack {
                            Image(systemName: "bubble.left.fill")
                                .foregroundStyle(Theme.accent)
                            Text(thread.title ?? "未命名对话")
                                .font(Typography.body)
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Text("\(thread.unreadCount) 未读")
                                .font(Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("全局搜索")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func scheduleSearch(_ text: String) {
        guard !text.isEmpty else { localResults = []; return }
        isSearching = true
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            await performSearch(text)
        }
    }

    private func performSearch(_ text: String) async {
        guard let api = session.api else { isSearching = false; return }
        do {
            let data = try await api.requestData(method: "GET", path: "/api/agents", query: [URLQueryItem(name: "scope", value: "mine")])
            guard let agents = try? JSONDecoder().decode([AgentSummary].self, from: data) else { isSearching = false; return }
            var found: [ThreadSummary] = []
            for agent in agents {
                if let td = try? await api.requestData(method: "GET", path: APIClient.agentPath(agent.agentId) + "/threads", query: [URLQueryItem(name: "limit", value: "50")]),
                   let threads = try? JSONDecoder().decode([ThreadSummary].self, from: td) {
                    for t in threads where (t.title ?? "").lowercased().contains(text.lowercased()) {
                        found.append(t)
                    }
                }
            }
            localResults = found
        } catch { }
        isSearching = false
    }
}

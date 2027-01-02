import SwiftUI

/// 待处理项模型：聚合 HITL 审批、执行失败、未读回复。
struct PendingItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case hitl
        case failure
        case unread
    }

    let id: String
    let kind: Kind
    let agent: AgentSummary
    let threadId: String?
    let title: String
    let subtitle: String
    let date: Date
}

@MainActor
final class PendingCenterStore: ObservableObject {
    @Published private(set) var items: [PendingItem] = []
    @Published private(set) var isLoading = false

    /// 聚合当前账号下的全部待处理项（不新增服务端接口，复用各专家状态）。
    func refresh(api: APIClient?) async {
        guard let api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let data = try await api.requestData(
                method: "GET", path: "/api/agents",
                query: [URLQueryItem(name: "scope", value: "mine")]
            )
            guard let agents = try? JSONDecoder().decode([AgentSummary].self, from: data) else { return }
            var collected: [PendingItem] = []
            for agent in agents {
                // 拉取各专家 threads
                if let threadData = try? await api.requestData(
                    method: "GET", path: APIClient.agentPath(agent.agentId) + "/threads",
                    query: [URLQueryItem(name: "limit", value: "20")]
                ),
                   let threads = try? JSONDecoder().decode([ThreadSummary].self, from: threadData) {
                    for thread in threads {
                        if thread.hitlPending != nil {
                            collected.append(PendingItem(
                                id: "hitl-\(thread.threadId)",
                                kind: .hitl,
                                agent: agent,
                                threadId: thread.threadId,
                                title: agent.name,
                                subtitle: "等待用户确认 / 审批",
                                date: thread.lastActive ?? Date()
                            ))
                        }
                        if thread.unreadCount > 0 {
                            collected.append(PendingItem(
                                id: "unread-\(thread.threadId)",
                                kind: .unread,
                                agent: agent,
                                threadId: thread.threadId,
                                title: agent.name,
                                subtitle: "收到 \(thread.unreadCount) 条新回复",
                                date: thread.lastActive ?? Date()
                            ))
                        }
                    }
                }
            }
            items = collected.sorted { $0.date > $1.date }
        } catch {
            // 静默失败，保留旧项
        }
    }
}

/// 「待处理中心」页：聚合展示待确认 HITL、未读回复等。
struct PendingCenterView: View {
    @EnvironmentObject private var session: AppSession
    @StateObject private var store = PendingCenterStore()
    @State private var route: ChatRoute?

    var body: some View {
        Group {
            if store.items.isEmpty {
                EmptyStateView(
                    title: "没有待处理事项",
                    systemImage: "checkmark.circle",
                    message: "当前没有等待审批的交互或未读回复。"
                )
            } else {
                List(store.items) { item in
                    Button {
                        if let threadId = item.threadId {
                            route = ChatRoute(agent: item.agent, thread: ThreadSummary(threadId: threadId))
                        }
                    } label: {
                        HStack(spacing: Theme.spacingM) {
                            Image(systemName: iconName(for: item.kind))
                                .font(Typography.symbol(.body))
                                .foregroundStyle(tint(for: item.kind))
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(Typography.body.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                Text(item.subtitle)
                                    .font(Typography.secondary)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(Typography.symbol(Typography.caption))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.vertical, Theme.spacingXS)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .refreshable {
                    await store.refresh(api: session.api)
                }
            }
        }
        .navigationTitle("待处理中心")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $route) { route in
            ChatView(agent: route.agent, initialThread: route.thread)
        }
        .task {
            await store.refresh(api: session.api)
        }
    }

    private func iconName(for kind: PendingItem.Kind) -> String {
        switch kind {
        case .hitl: return "exclamationmark.circle.fill"
        case .failure: return "xmark.octagon.fill"
        case .unread: return "bubble.left.fill"
        }
    }

    private func tint(for kind: PendingItem.Kind) -> Color {
        switch kind {
        case .hitl: return Theme.warning
        case .failure: return Theme.destructive
        case .unread: return Theme.accent
        }
    }
}

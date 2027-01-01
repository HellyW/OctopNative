import SwiftUI

/// History threads of one expert, presented from inside the chat page.
/// Selecting a row switches the chat to that thread.
struct ThreadListView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dismiss) private var dismiss

    var agent: AgentSummary
    var currentThreadId: String
    var onSelect: (ThreadSummary) -> Void

    @State private var threads: [ThreadSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    /// Global frames of visible rows, for the delete shatter burst.
    @State private var rowFrames: [String: CGRect] = [:]

    var body: some View {
        NavigationStack {
            Group {
                if threads.isEmpty && isLoading {
                    LoadingStateView(text: "加载对话…")
                } else if threads.isEmpty {
                    EmptyStateView(
                        title: "暂无历史对话",
                        systemImage: "clock.arrow.circlepath",
                        message: errorMessage ?? "新建一个对话开始聊天。"
                    )
                } else {
                    List {
                        ForEach(threads) { thread in
                            Button {
                                onSelect(thread)
                                dismiss()
                            } label: {
                                row(thread)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .leading) {
                                Button {
                                    Task { await togglePin(thread) }
                                } label: {
                                    Label(
                                        thread.pinned ? "取消置顶" : "置顶",
                                        systemImage: thread.pinned ? "pin.slash" : "pin"
                                    )
                                }
                                .tint(Theme.warning)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await delete(thread) }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .background {
                                // Row frame for the delete shatter burst.
                                GeometryReader { proxy in
                                    Color.clear.onAppear {
                                        rowFrames[thread.threadId] =
                                            proxy.frame(in: .global)
                                    }
                                    .onChange(
                                        of: proxy.frame(in: .global)
                                    ) { _, frame in
                                        rowFrames[thread.threadId] = frame
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("历史对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await createThread() }
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(Typography.symbol(Typography.body))
                    }
                    .accessibilityLabel("新建对话")
                }
            }
            .refreshable { await load() }
            .errorAlert($errorMessage)
            .task { await load() }
        }
    }

    private func row(_ thread: ThreadSummary) -> some View {
        HStack(spacing: Theme.spacingS) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Theme.spacingS) {
                    if thread.pinned {
                        Image(systemName: "pin.fill")
                            .font(Typography.symbol(Typography.micro))
                            .foregroundStyle(Theme.warning)
                    }
                    Text(thread.displayTitle)
                        .font(Typography.body)
                        .lineLimit(1)
                    if thread.turnActive {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                if let lastActive = thread.lastActive {
                    Text(ChatTimeFormatter.string(from: lastActive))
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            UnreadBadge(count: thread.unreadCount)
            if thread.threadId == currentThreadId {
                Image(systemName: "checkmark")
                    .font(Typography.symbol(Typography.body))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.vertical, Theme.spacingXS)
        .frame(minHeight: Theme.minTouchTarget)
        .contentShape(Rectangle())
    }

    private var threadsPath: String {
        APIClient.agentPath(agent.agentId) + "/threads"
    }

    private func threadPath(_ thread: ThreadSummary) -> String {
        threadsPath + "/" + APIClient.encodeComponent(thread.threadId)
    }

    private func load() async {
        guard let api = session.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            threads = try await api.send(
                method: "GET", path: threadsPath,
                query: [URLQueryItem(name: "limit", value: "50")]
            )
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createThread() async {
        guard let api = session.api else { return }
        do {
            let created: CreatedThread = try await api.send(method: "POST", path: threadsPath)
            onSelect(created.asSummary())
            dismiss()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private struct PinBody: Encodable {
        var pinned: Bool
    }

    private func togglePin(_ thread: ThreadSummary) async {
        guard let api = session.api else { return }
        do {
            let updated: ThreadSummary = try await api.send(
                method: "PATCH", path: threadPath(thread),
                body: PinBody(pinned: !thread.pinned)
            )
            Haptics.selection()
            withAnimation {
                if let index = threads.firstIndex(where: { $0.threadId == thread.threadId }) {
                    threads[index] = updated
                }
                threads.sort { lhs, rhs in
                    if lhs.pinned != rhs.pinned { return lhs.pinned }
                    return (lhs.lastActive ?? .distantPast) > (rhs.lastActive ?? .distantPast)
                }
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ thread: ThreadSummary) async {
        guard let api = session.api else { return }
        do {
            try await api.sendVoid(method: "DELETE", path: threadPath(thread))
            Haptics.light()
            if let frame = rowFrames[thread.threadId] {
                ParticleShatter.burst(
                    text: thread.displayTitle, frame: frame
                )
            }
            withAnimation {
                threads.removeAll { $0.threadId == thread.threadId }
            }
        } catch let error as APIError {
            if error.status == 409 {
                errorMessage = "该对话正在回复中，暂时不能删除。等回复结束后再试。"
            } else {
                errorMessage = error.displayMessage
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

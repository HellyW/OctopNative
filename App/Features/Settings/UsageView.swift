import SwiftUI

/// Token usage roll-up (`GET /api/usage/summary`). Servers without
/// the usage ledger answer 404 → shown as unsupported, not an error.
struct UsageView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var window = "last_30d"
    @State private var granularity = "by_day"
    @State private var summary: UsageSummary?
    @State private var isLoading = false
    @State private var isUnsupported = false
    @State private var errorMessage: String?

    private let windows: [(String, String)] = [
        ("today", "今天"),
        ("yesterday", "昨天"),
        ("last_7d", "近 7 天"),
        ("last_30d", "近 30 天"),
        ("all", "全部"),
    ]

    var body: some View {
        List {
            Section {
                Picker("时间范围", selection: $window) {
                    ForEach(windows, id: \.0) { value, title in
                        Text(title).tag(value)
                    }
                }
                Picker("分组", selection: $granularity) {
                    Text("按天").tag("by_day")
                    Text("按专家").tag("by_agent")
                    Text("按模型").tag("by_model")
                    Text("总计").tag("total")
                }
                .pickerStyle(.segmented)
            }
            .onChange(of: window) { _, _ in
                Haptics.selection()
                Task { await load() }
            }
            .onChange(of: granularity) { _, _ in
                Haptics.selection()
                Task { await load() }
            }

            if isUnsupported {
                Section {
                    UnsupportedCapabilityView(
                        capability: .usage, state: .unsupported
                    ) {
                        session.capabilities.reset(.usage)
                        Task { await load() }
                    }
                    .listRowBackground(Color.clear)
                }
            } else if isLoading && summary == nil {
                Section {
                    HStack(spacing: Theme.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("加载用量…").foregroundStyle(Theme.textSecondary)
                    }
                }
            } else if let summary {
                Section("总览") {
                    LabeledContent("总 Token", value: Self.number(summary.totalTokens))
                    LabeledContent("输入", value: Self.number(summary.inputTokens))
                    LabeledContent("输出", value: Self.number(summary.outputTokens))
                    LabeledContent("思考", value: Self.number(summary.reasoningTokens))
                    LabeledContent("缓存命中", value: "\(summary.cacheHitPercent)%")
                    LabeledContent("模型调用", value: Self.number(summary.modelCalls))
                    LabeledContent("对话轮次", value: Self.number(summary.turns))
                    LabeledContent(
                        "平均每轮",
                        value: Self.number(Int(summary.avgPerTurn.rounded()))
                    )
                }
                if !summary.buckets.isEmpty {
                    Section("明细") {
                        ForEach(summary.buckets) { bucket in
                            HStack {
                                VStack(
                                    alignment: .leading,
                                    spacing: Theme.spacingXS
                                ) {
                                    Text(bucket.displayLabel)
                                        .lineLimit(
                                            dynamicTypeSize.isAccessibilitySize
                                                ? 2 : 1)
                                    Text("\(bucket.turns) 轮")
                                        .font(Typography.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                Spacer()
                                Text(Self.number(bucket.totalTokens))
                                    .foregroundStyle(Theme.textSecondary)
                                    .monospacedDigit()
                            }
                            .frame(minHeight: Theme.minTouchTarget)
                            .transition(.opacity)
                        }
                    }
                }
            } else if let errorMessage {
                Section {
                    ErrorBannerView(message: errorMessage) {
                        Task { await load() }
                    }
                }
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion), value: summary)
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: isUnsupported
        )
        .animation(
            Theme.quick(reduceMotion: reduceMotion), value: isLoading)
        .navigationTitle("用量统计")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()

    static func number(_ value: Int) -> String {
        numberFormatter.string(from: NSNumber(value: value))
            ?? String(value)
    }

    private func load() async {
        guard let api = session.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            summary = try await api.send(
                method: "GET", path: "/api/usage/summary",
                query: [
                    URLQueryItem(name: "window", value: window),
                    URLQueryItem(name: "granularity", value: granularity),
                ]
            )
            isUnsupported = false
            session.capabilities.mark(.usage, .supported)
            errorMessage = nil
        } catch let error as APIError {
            if error.isMissingEndpoint {
                isUnsupported = true
                session.capabilities.mark(.usage, .unsupported)
                summary = nil
            } else {
                errorMessage = error.displayMessage
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

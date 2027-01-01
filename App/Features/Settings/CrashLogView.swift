import SwiftUI
import UIKit

/// 「崩溃日志」页：本地记录列表 + 一键导出（系统分享面板）+ 清空。
/// 数据仅存本机（Application Support/OctopCrash），不上传。
struct CrashLogView: View {
    @State private var records: [CrashRecord] = []
    @State private var exportURL: URL?
    @State private var showingClearConfirm = false

    var body: some View {
        Group {
            if records.isEmpty {
                EmptyStateView(
                    title: "暂无崩溃记录",
                    systemImage: "ladybug",
                    message:
                        "应用崩溃后这里会出现本地记录；MX 报告由系统按天批量送达。"
                )
            } else {
                List {
                    ForEach(records) { record in
                        recordRow(record)
                    }
                }
                .refreshable { await refresh() }
            }
        }
        .navigationTitle("崩溃日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: Theme.spacingS) {
                    if let exportURL {
                        ShareLink(
                            item: exportURL,
                            preview: SharePreview("Octop 崩溃日志")
                        ) {
                            Label("导出", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button(role: .destructive) {
                        showingClearConfirm = true
                    } label: {
                        Label("清空", systemImage: "trash")
                    }
                    .disabled(records.isEmpty)
                }
            }
        }
        .confirmationDialog(
            "清空全部崩溃记录？", isPresented: $showingClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                ParticleShatter.burst(
                    text: "崩溃日志",
                    frame: CGRect(
                        x: UIScreen.main.bounds.midX,
                        y: UIScreen.main.bounds.midY,
                        width: 1, height: 1
                    ),
                    tint: Theme.destructive
                )
                CrashLogVault.clearAll()
                Task { await refresh() }
            }
            Button("取消", role: .cancel) {}
        }
        .task { await refresh() }
    }

    /// 列表与导出都是文件 IO + JSON 解析（≤60 条，含可能数 MB 的 MX
    /// 载荷），放后台执行避免阻塞主线程。
    private func refresh() async {
        let (listed, report) = await Task.detached(priority: .userInitiated) {
            (CrashLogVault.listRecords(), CrashLogVault.exportReport())
        }.value
        records = listed
        exportURL = report
    }

    private func recordRow(_ record: CrashRecord) -> some View {
        HStack(spacing: Theme.spacingM) {
            Image(systemName: record.kind.icon)
                .font(Typography.symbol(Typography.secondary))
                .foregroundStyle(tint(of: record.kind))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text(record.kind.title)
                    .font(Typography.body)
                    .foregroundStyle(Theme.textPrimary)
                Text(metaText(record))
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
        .padding(.vertical, Theme.spacingXS)
    }

    private func metaText(_ record: CrashRecord) -> String {
        let size = ByteSizeText.string(record.sizeBytes) ?? "—"
        return "\(ChatTimeFormatter.string(from: record.date)) · \(size)"
    }

    private func tint(of kind: CrashRecordKind) -> Color {
        switch kind {
        case .mxCrash, .signal, .exception: return Theme.destructive
        case .mxHang: return Theme.warning
        case .mxOther: return Theme.textSecondary
        }
    }
}

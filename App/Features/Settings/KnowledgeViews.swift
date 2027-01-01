import SwiftUI
import UniformTypeIdentifiers

/// Knowledge bases (`/api/knowledge-bases`): list, document tree,
/// text preview, upload / new-text / delete. Write entries are hidden
/// when the user lacks the module permission or ownership.
struct KnowledgeListView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var bases: [KnowledgeBase] = []
    @State private var capability: KnowledgeCapability?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingCreate = false
    @State private var isUnsupported = false
    @State private var newName = ""
    @State private var newDescription = ""
    @State private var newShared = false
    /// Global frames of visible rows, for the delete shatter burst.
    @State private var rowFrames: [String: CGRect] = [:]

    private var canCreate: Bool {
        guard let user = session.user else { return false }
        return user.role == "admin" || user.permissions.contains("knowledge_bases")
    }

    var body: some View {
        List {
            if isLoading && bases.isEmpty {
                Section {
                    HStack(spacing: Theme.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("加载知识库…").foregroundStyle(Theme.textSecondary)
                    }
                }
            } else if isUnsupported {
                Section {
                    UnsupportedCapabilityView(
                        capability: .knowledge, state: .unsupported
                    ) {
                        session.capabilities.reset(.knowledge)
                        Task { await load() }
                    }
                    .listRowBackground(Color.clear)
                }
            } else if bases.isEmpty {
                Section {
                    EmptyStateView(
                        title: "暂无知识库",
                        systemImage: "books.vertical",
                        message: errorMessage ?? "还没有可用的知识库。"
                    )
                }
            } else {
                Section {
                    ForEach(bases) { base in
                        NavigationLink {
                            KnowledgeDocumentsView(
                                base: base,
                                prefix: "",
                                maxDocumentBytes: capability?.maxDocumentBytes
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                                HStack(spacing: Theme.spacingS) {
                                    Text(base.name).lineLimit(1)
                                    if base.shared {
                                        Text("共享")
                                            .font(Typography.micro)
                                            .padding(.horizontal, Theme.spacingXS)
                                            .padding(.vertical, Theme.spacingXS)
                                            .background(Theme.overlayPressed, in: Capsule())
                                    }
                                    if base.defaultOpen {
                                        Text("默认开启")
                                            .font(Typography.micro)
                                            .padding(.horizontal, Theme.spacingXS)
                                            .padding(.vertical, Theme.spacingXS)
                                            .background(Theme.overlayPressed, in: Capsule())
                                    }
                                }
                                Text(detailText(base))
                                    .font(Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.vertical, Theme.spacingXS)
                            .frame(minHeight: Theme.minTouchTarget)
                        }
                        .swipeActions(edge: .trailing) {
                            if base.canWrite(user: session.user) {
                                Button(role: .destructive) {
                                    Haptics.warning()
                                    Task { await delete(base) }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        .background {
                            GeometryReader { proxy in
                                Color.clear.onAppear {
                                    rowFrames[base.id] =
                                        proxy.frame(in: .global)
                                }
                                .onChange(
                                    of: proxy.frame(in: .global)
                                ) { _, frame in
                                    rowFrames[base.id] = frame
                                }
                            }
                        }
                    }
                }
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: bases.map(\.id)
        )
        .navigationTitle("知识库")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if canCreate {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingCreate = true
                    } label: {
                        Image(systemName: "plus")
                        .font(Typography.symbol(Typography.body))
                    }
                    .accessibilityLabel("新建知识库")
                }
            }
        }
        .sheet(isPresented: $showingCreate) {
            NavigationStack {
                Form {
                    Section {
                        TextField("名称", text: $newName)
                            .frame(minHeight: Theme.minTouchTarget)
                        TextField("描述（可选）", text: $newDescription, axis: .vertical)
                            .lineLimit(1...3)
                        Toggle("共享给其他用户", isOn: $newShared).tint(Theme.switchOn)
                    }
                }
                .navigationTitle("新建知识库")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") { showingCreate = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("创建") {
                            Task { await create() }
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .errorAlert($errorMessage)
    }

    private func detailText(_ base: KnowledgeBase) -> String {
        var parts: [String] = []
        if let docCount = base.docCount {
            parts.append("\(docCount) 篇文档")
        }
        if let owner = base.ownerUsername, !owner.isEmpty {
            parts.append(owner)
        }
        if let description = base.description, !description.isEmpty {
            parts.append(description)
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func load() async {
        guard let api = session.api else { return }
        isLoading = true
        defer { isLoading = false }
        capability = try? await api.send(
            method: "GET", path: "/api/knowledge-bases/capability"
        )
        do {
            bases = try await api.send(method: "GET", path: "/api/knowledge-bases")
            isUnsupported = false
            session.capabilities.mark(.knowledge, .supported)
            errorMessage = nil
        } catch let error as APIError {
            if error.isMissingEndpoint {
                isUnsupported = true
                session.capabilities.mark(.knowledge, .unsupported)
            } else {
                errorMessage = error.displayMessage
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private struct CreateBody: Encodable {
        var name: String
        var description: String
        var shared: Bool
    }

    private func create() async {
        guard let api = session.api else { return }
        do {
            let _: KnowledgeBase = try await api.send(
                method: "POST", path: "/api/knowledge-bases",
                body: CreateBody(
                    name: newName.trimmingCharacters(in: .whitespaces),
                    description: newDescription.trimmingCharacters(in: .whitespaces),
                    shared: newShared
                )
            )
            Haptics.success()
            showingCreate = false
            newName = ""
            newDescription = ""
            newShared = false
            await load()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ base: KnowledgeBase) async {
        guard let api = session.api else { return }
        do {
            try await api.sendVoid(
                method: "DELETE",
                path: "/api/knowledge-bases/"
                    + APIClient.encodeComponent(base.knowledgeBaseId)
            )
            if let frame = rowFrames[base.id] {
                ParticleShatter.burst(
                    text: base.name, frame: frame
                )
            }
            withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                bases.removeAll { $0.id == base.id }
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// One level of a knowledge base's document tree (`?prefix=`).
struct KnowledgeDocumentsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var base: KnowledgeBase
    var prefix: String
    var maxDocumentBytes: Int?

    @State private var documents: [KnowledgeDocument] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingFileImporter = false
    @State private var showingNewText = false
    @State private var noticeMessage: String?
    /// Global frames of visible rows, for the delete shatter burst.
    @State private var rowFrames: [String: CGRect] = [:]

    private var canWrite: Bool {
        base.canWrite(user: session.user)
    }

    private var title: String {
        if prefix.isEmpty { return base.name }
        return (prefix as NSString).lastPathComponent
    }

    var body: some View {
        List {
            if isLoading && documents.isEmpty {
                Section {
                    HStack(spacing: Theme.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("加载文档…").foregroundStyle(Theme.textSecondary)
                    }
                }
            } else if documents.isEmpty {
                Section {
                    EmptyStateView(
                        title: "暂无文档",
                        systemImage: "doc.text",
                        message: canWrite
                            ? "上传文件或新建文本，索引后专家就能检索。"
                            : "这个知识库还没有文档。"
                    )
                }
            } else {
                Section {
                    ForEach(documents) { document in
                        row(document)
                            .background {
                                GeometryReader { proxy in
                                    Color.clear.onAppear {
                                        rowFrames[document.id] =
                                            proxy.frame(in: .global)
                                    }
                                    .onChange(
                                        of: proxy.frame(in: .global)
                                    ) { _, frame in
                                        rowFrames[document.id] = frame
                                    }
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                if canWrite && !document.isDir {
                                    Button {
                                        Haptics.light()
                                        Task { await reindex(document) }
                                    } label: {
                                        Label("重新索引", systemImage: "arrow.clockwise")
                                    }
                                    .tint(Theme.accent)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                if canWrite {
                                    Button(role: .destructive) {
                                        Haptics.warning()
                                        Task { await delete(document) }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                            .contextMenu {
                                if canWrite && !document.isDir {
                                    Button {
                                        Haptics.light()
                                        Task { await reindex(document) }
                                    } label: {
                                        Label("重新索引", systemImage: "arrow.clockwise")
                                    }
                                }
                                if canWrite {
                                    Button(role: .destructive) {
                                        Haptics.warning()
                                        Task { await delete(document) }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                    }
                }
            }
            if let noticeMessage {
                Section {
                    Text(noticeMessage)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.success)
                        .transition(.opacity)
                }
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: documents.map(\.id)
        )
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: noticeMessage
        )
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showingFileImporter = true
                        } label: {
                            Label("上传文件", systemImage: "arrow.up.doc")
                        }
                        Button {
                            showingNewText = true
                        } label: {
                            Label("新建文本", systemImage: "square.and.pencil")
                        }
                    } label: {
                        Image(systemName: "plus")
                        .font(Typography.symbol(Typography.body))
                    }
                    .accessibilityLabel("添加文档")
                }
            }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task { await upload(urls) }
            }
        }
        .sheet(isPresented: $showingNewText) {
            KnowledgeNewTextView(base: base, prefix: prefix) {
                Task { await load() }
            }
            .environmentObject(session)
        }
        .refreshable { await load() }
        .task { await loadAndPoll() }
        .errorAlert($errorMessage)
    }

    @ViewBuilder
    private func row(_ document: KnowledgeDocument) -> some View {
        if document.isDir {
            NavigationLink {
                KnowledgeDocumentsView(
                    base: base,
                    prefix: document.path,
                    maxDocumentBytes: maxDocumentBytes
                )
            } label: {
                documentLabel(document)
            }
        } else {
            NavigationLink {
                KnowledgePreviewView(base: base, document: document)
            } label: {
                documentLabel(document)
            }
        }
    }

    private func documentLabel(_ document: KnowledgeDocument) -> some View {
        HStack(spacing: Theme.spacingM) {
            Image(systemName: document.isDir ? "folder.fill" : "doc.text")
                .font(Typography.symbol(Typography.secondary))
                .foregroundStyle(document.isDir ? Theme.accent : Theme.textSecondary)
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text(document.filename).lineLimit(1)
                Text(detailText(document))
                    .font(Typography.caption)
                    .foregroundStyle(
                        document.status == "failed"
                            ? Theme.destructive : Theme.textSecondary
                    )
                    .lineLimit(1)
            }
            Spacer()
            if document.isIndexing {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, Theme.spacingXS)
        .frame(minHeight: Theme.minTouchTarget)
    }

    private func detailText(_ document: KnowledgeDocument) -> String {
        var parts: [String] = []
        if let statusText = document.statusText {
            parts.append(statusText)
        }
        if let size = ByteSizeText.string(document.byteSize) {
            parts.append(size)
        }
        if let chunkCount = document.chunkCount, chunkCount > 0 {
            parts.append("\(chunkCount) 段")
        }
        if document.status == "failed",
           let errorMessage = document.errorMessage, !errorMessage.isEmpty {
            parts.append(errorMessage)
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var documentsPath: String {
        "/api/knowledge-bases/"
            + APIClient.encodeComponent(base.knowledgeBaseId) + "/documents"
    }

    private func load() async {
        guard let api = session.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            documents = try await api.send(
                method: "GET", path: documentsPath,
                query: prefix.isEmpty
                    ? [] : [URLQueryItem(name: "prefix", value: prefix)]
            )
            documents.sort {
                if $0.isDir != $1.isDir { return $0.isDir }
                return $0.filename < $1.filename
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Indexing is asynchronous; poll while anything is pending.
    private func loadAndPoll() async {
        await load()
        for _ in 0..<40 {
            guard documents.contains(where: { $0.isIndexing }) else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled { return }
            await load()
        }
    }

    private func upload(_ urls: [URL]) async {
        guard let api = session.api else { return }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            guard let data else {
                errorMessage = "无法读取 \(url.lastPathComponent)。"
                continue
            }
            if let maxDocumentBytes, data.count > maxDocumentBytes {
                errorMessage = "\(url.lastPathComponent) 超过大小上限 "
                    + (ByteSizeText.string(maxDocumentBytes) ?? "")
                continue
            }
            let type = UTType(filenameExtension: url.pathExtension)
            var extra: [String: String] = [:]
            if !prefix.isEmpty {
                extra["path"] = prefix + "/" + url.lastPathComponent
            }
            do {
                let _: KnowledgeDocument = try await api.uploadMultipart(
                    path: documentsPath,
                    fieldName: "upload",
                    filename: url.lastPathComponent,
                    mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                    fileData: data,
                    extraFields: extra
                )
                noticeMessage = "已上传 \(url.lastPathComponent)，索引中。"
            } catch let error as APIError {
                errorMessage = error.displayMessage
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        await loadAndPoll()
    }

    private func delete(_ document: KnowledgeDocument) async {
        guard let api = session.api, !document.documentId.isEmpty else { return }
        do {
            try await api.sendVoid(
                method: "DELETE",
                path: documentsPath + "/"
                    + APIClient.encodeComponent(document.documentId)
            )
            if let frame = rowFrames[document.id] {
                ParticleShatter.burst(
                    text: document.filename, frame: frame
                )
            }
            withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                documents.removeAll { $0.id == document.id }
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reindex(_ document: KnowledgeDocument) async {
        guard let api = session.api, !document.documentId.isEmpty else { return }
        do {
            try await api.sendVoid(
                method: "POST",
                path: documentsPath + "/"
                    + APIClient.encodeComponent(document.documentId) + "/reindex"
            )
            noticeMessage = "已重新索引 \(document.filename)。"
            await loadAndPoll()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct KnowledgeNewTextView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var base: KnowledgeBase
    var prefix: String
    var onCreated: () -> Void

    @State private var name = ""
    @State private var content = ""
    @State private var isBusy = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .frame(minHeight: Theme.minTouchTarget)
                    TextField("内容（Markdown）", text: $content, axis: .vertical)
                        .lineLimit(6...14)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(Typography.caption)
                            .foregroundStyle(Theme.destructive)
                            .transition(.opacity)
                    }
                }
            }
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: errorMessage
            )
            .navigationTitle("新建文本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("创建") {
                        Task { await create() }
                    }
                    .disabled(
                        isBusy
                            || name.trimmingCharacters(in: .whitespaces).isEmpty
                            || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }

    private struct CreateTextBody: Encodable {
        var name: String
        var format: String
        var content: String
        var path: String?
    }

    private func create() async {
        guard let api = session.api else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let _: KnowledgeDocument = try await api.send(
                method: "POST",
                path: "/api/knowledge-bases/"
                    + APIClient.encodeComponent(base.knowledgeBaseId)
                    + "/documents/text",
                body: CreateTextBody(
                    name: name.trimmingCharacters(in: .whitespaces),
                    format: "md",
                    content: content,
                    path: prefix.isEmpty ? nil : prefix
                )
            )
            Haptics.success()
            onCreated()
            dismiss()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Extracted-text preview. The server parses (and may OCR) during the
/// request, so this call gets a 120 s timeout.
struct KnowledgePreviewView: View {
    @EnvironmentObject private var session: AppSession

    var base: KnowledgeBase
    var document: KnowledgeDocument

    @State private var preview: KnowledgePreview?
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && preview == nil {
                LoadingStateView(text: "解析文档…")
            } else if let preview {
                ScrollView {
                    Text(preview.text.isEmpty ? "（无可提取文本）" : preview.text)
                        .font(Typography.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            } else {
                EmptyStateView(
                    title: "无法预览",
                    systemImage: "doc.text.magnifyingglass",
                    message: errorMessage ?? "文档预览不可用。"
                )
            }
        }
        .navigationTitle(document.filename)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task { await load() }
    }

    private func load() async {
        guard let api = session.api, !document.documentId.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            preview = try await api.send(
                method: "GET",
                path: "/api/knowledge-bases/"
                    + APIClient.encodeComponent(base.knowledgeBaseId)
                    + "/documents/"
                    + APIClient.encodeComponent(document.documentId)
                    + "/preview",
                timeout: 120
            )
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

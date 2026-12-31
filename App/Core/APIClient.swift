import Foundation

/// Server error in the Octop envelope `{error:{code,message,details}}`,
/// or a synthesised one for transport / bare-FastAPI failures.
struct APIError: Error, Equatable, Sendable {
    var status: Int
    var code: String
    var message: String

    var isUnauthorized: Bool { status == 401 }
    var isUserDisabled: Bool { status == 403 && code == "USER_DISABLED" }
    /// A route the server does not have (older release).
    var isMissingEndpoint: Bool { status == 404 || status == 405 }

    var displayMessage: String {
        if !message.isEmpty { return message }
        return "请求失败（\(status)）"
    }

    /// Parses an error body. Handles the Octop envelope, FastAPI's bare
    /// `{"detail": ...}`, and the setup-required body.
    static func parse(status: Int, data: Data) -> APIError {
        if let object = try? JSONSerialization.jsonObject(with: data),
           let dict = object as? [String: Any] {
            if let error = dict["error"] as? [String: Any] {
                return APIError(
                    status: status,
                    code: error["code"] as? String ?? "HTTP_\(status)",
                    message: error["message"] as? String ?? ""
                )
            }
            if let setup = dict["setup_required"] as? Bool, setup {
                return APIError(
                    status: status,
                    code: "SETUP_REQUIRED",
                    message: "服务器尚未初始化，请先在网页控制台完成设置。"
                )
            }
            if let detail = dict["detail"] as? String {
                return APIError(status: status, code: "HTTP_\(status)", message: detail)
            }
        }
        return APIError(status: status, code: "HTTP_\(status)", message: "")
    }

    static func transport(_ error: Error) -> APIError {
        APIError(status: 0, code: "NETWORK", message: error.localizedDescription)
    }
}

/// HTTP client for one user-configured Octop server.
///
/// - Bearer auth; sliding renewal via `X-Octop-Access-Token` response
///   header is intercepted here and reported through `onTokenRenewed`.
/// - Base URL may carry a sub-path prefix; paths are appended to it.
@MainActor
final class APIClient {
    let baseURL: URL
    private(set) var token: String?
    var onTokenRenewed: (@MainActor (String) -> Void)?
    /// Transport verdict per request: true once an HTTP response
    /// arrived (≥400 still proves the link), false on network-layer
    /// failure. Feeds the channel monitor's failure counter; never
    /// reports business errors as link failures.
    var onTransportResult: (@MainActor (Bool) -> Void)?

    private let session: URLSession

    init(baseURL: URL, token: String?) {
        self.baseURL = baseURL
        self.token = token
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        session = URLSession(configuration: configuration)
    }

    func setToken(_ newToken: String?) {
        token = newToken
    }

    // MARK: - Base URL normalisation

    /// Accepts `host`, `host:port`, `https://host/prefix/` etc. Adds
    /// `https://` when no scheme is present, strips trailing slashes,
    /// query and fragment. Returns nil for anything without a host.
    nonisolated static func normalizeBaseURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        var path = components.path
        while path.hasSuffix("/") {
            path = String(path.dropLast())
        }
        components.path = path
        return components.url
    }

    /// Percent-encodes one path component (bridge ids contain `:`).
    nonisolated static func encodeComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    nonisolated static func agentPath(_ agentId: String) -> String {
        "/api/agents/" + encodeComponent(agentId)
    }

    /// `/api/agents/{id}/threads/{threadId}` — the one path shape
    /// every thread-scoped call shares; suffixes append to it.
    static func threadPath(agentId: String, threadId: String) -> String {
        agentPath(agentId) + "/threads/" + encodeComponent(threadId)
    }

    // MARK: - URL building

    func makeURL(path: String, query: [URLQueryItem] = []) -> URL? {
        let base = baseURL.absoluteString
        let joined = base + (path.hasPrefix("/") ? path : "/" + path)
        guard var components = URLComponents(string: joined) else { return nil }
        if !query.isEmpty {
            components.queryItems = query
        }
        return components.url
    }

    /// Absolute URL for a server-relative path (media preview / download),
    /// with the session token attached for direct loading.
    func absoluteURL(serverRelativePath: String) -> URL? {
        if serverRelativePath.hasPrefix("http://") || serverRelativePath.hasPrefix("https://") {
            return URL(string: serverRelativePath)
        }
        guard var components = URLComponents(string: baseURL.absoluteString + serverRelativePath) else {
            return nil
        }
        if let token {
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "access_token", value: token))
            components.queryItems = items
        }
        return components.url
    }

    // MARK: - Requests

    private func makeRequest(
        method: String,
        path: String,
        query: [URLQueryItem],
        bodyData: Data?,
        anonymous: Bool,
        contentType: String = "application/json",
        timeout: TimeInterval? = nil
    ) -> URLRequest? {
        guard let url = makeURL(path: path, query: query) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bodyData {
            request.httpBody = bodyData
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if !anonymous, let token {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Intercepts the sliding-renewal header on any authenticated response.
    func handleRenewal(_ response: HTTPURLResponse) {
        guard let renewed = response.value(forHTTPHeaderField: "X-Octop-Access-Token"),
              !renewed.isEmpty, renewed != token else {
            return
        }
        token = renewed
        onTokenRenewed?(renewed)
    }

    /// Core request returning raw data; throws APIError on HTTP >= 400.
    func requestData(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        bodyData: Data? = nil,
        anonymous: Bool = false,
        contentType: String = "application/json",
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        guard let request = makeRequest(
            method: method, path: path, query: query, bodyData: bodyData,
            anonymous: anonymous, contentType: contentType, timeout: timeout
        ) else {
            throw APIError(status: 0, code: "BAD_URL", message: "服务器地址无效")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            onTransportResult?(false)
            throw APIError.transport(error)
        }
        guard let http = response as? HTTPURLResponse else {
            onTransportResult?(false)
            throw APIError(status: 0, code: "NETWORK", message: "服务器无响应")
        }
        onTransportResult?(true)
        handleRenewal(http)
        if http.statusCode >= 400 {
            throw APIError.parse(status: http.statusCode, data: data)
        }
        return data
    }

    func send<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        bodyData: Data? = nil,
        anonymous: Bool = false,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        let data = try await requestData(
            method: method, path: path, query: query, bodyData: bodyData,
            anonymous: anonymous, timeout: timeout
        )
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError(status: 0, code: "DECODE", message: "服务器返回了无法识别的数据")
        }
    }

    func send<Body: Encodable, T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Body,
        anonymous: Bool = false
    ) async throws -> T {
        let bodyData = try JSONEncoder().encode(body)
        return try await send(
            method: method, path: path, query: query, bodyData: bodyData, anonymous: anonymous
        )
    }

    func sendVoid(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        bodyData: Data? = nil,
        anonymous: Bool = false
    ) async throws {
        _ = try await requestData(
            method: method, path: path, query: query, bodyData: bodyData, anonymous: anonymous
        )
    }

    func sendVoid<Body: Encodable>(
        method: String,
        path: String,
        body: Body,
        anonymous: Bool = false
    ) async throws {
        let bodyData = try JSONEncoder().encode(body)
        try await sendVoid(method: method, path: path, bodyData: bodyData, anonymous: anonymous)
    }


    // MARK: - Multipart upload & authenticated download

    /// Multipart POST with one file part plus optional text fields.
    /// Chat uploads use field `file`; knowledge uploads use `upload`.
    func uploadMultipart<T: Decodable>(
        path: String,
        fieldName: String,
        filename: String,
        mimeType: String,
        fileData: Data,
        extraFields: [String: String] = [:]
    ) async throws -> T {
        let boundary = "octop-" + UUID().uuidString
        var body = Data()
        func appendText(_ text: String) {
            body.append(Data(text.utf8))
        }
        for (name, value) in extraFields.sorted(by: { $0.key < $1.key }) {
            appendText("--\(boundary)\r\n")
            appendText("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            appendText(value + "\r\n")
        }
        let safeFilename = filename.replacingOccurrences(of: "\"", with: "_")
        appendText("--\(boundary)\r\n")
        appendText(
            "Content-Disposition: form-data; name=\"\(fieldName)\"; "
                + "filename=\"\(safeFilename)\"\r\n"
        )
        appendText("Content-Type: \(mimeType)\r\n\r\n")
        body.append(fileData)
        appendText("\r\n--\(boundary)--\r\n")

        let data = try await requestData(
            method: "POST", path: path, bodyData: body,
            contentType: "multipart/form-data; boundary=\(boundary)",
            timeout: 180
        )
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError(status: 0, code: "DECODE", message: "服务器返回了无法识别的数据")
        }
    }

    /// Authenticated GET of a server-relative path (media preview /
    /// workspace download) or an absolute URL on the same server.
    /// The Bearer header carries the token; it is never put in the URL.
    func downloadData(serverRelativePath: String) async throws -> Data {
        let url: URL?
        if serverRelativePath.hasPrefix("http://")
            || serverRelativePath.hasPrefix("https://") {
            url = URL(string: serverRelativePath)
        } else {
            url = URL(string: baseURL.absoluteString + serverRelativePath)
        }
        guard let url else {
            throw APIError(status: 0, code: "BAD_URL", message: "文件地址无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        if let token {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.transport(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError(status: 0, code: "NETWORK", message: "服务器无响应")
        }
        handleRenewal(http)
        if http.statusCode >= 400 {
            throw APIError.parse(status: http.statusCode, data: data)
        }
        return data
    }

    /// `POST /api/agents/{id}/threads` — one new empty thread. Shared by
    /// the thread list, the drawer and the long-press new-chat action.
    func createThread(agentId: String) async throws -> CreatedThread {
        try await send(
            method: "POST", path: APIClient.agentPath(agentId) + "/threads"
        )
    }

    /// Media preview path for a workspace file (pictures/video/audio).
    static func mediaPreviewPath(agentId: String, workspacePath: String, mediaType: String?) -> String {
        var items = [URLQueryItem(name: "source", value: workspacePath)]
        if let mediaType, !mediaType.isEmpty {
            items.append(URLQueryItem(name: "mime_type", value: mediaType))
        }
        var components = URLComponents()
        components.path = agentPath(agentId) + "/media/preview"
        components.queryItems = items
        return components.string ?? agentPath(agentId) + "/media/preview"
    }

    /// Workspace download path for a file (everything else).
    static func workspaceDownloadPath(agentId: String, workspacePath: String) -> String {
        var components = URLComponents()
        components.path = agentPath(agentId) + "/workspace/download"
        components.queryItems = [URLQueryItem(name: "path", value: workspacePath)]
        return components.string ?? agentPath(agentId) + "/workspace/download"
    }

    // MARK: - HITL resume (SSE)

    private struct HitlResumeBody: Encodable {
        var threadId: String
        var decisions: [HitlDecision]
        var pendingId: String?

        enum CodingKeys: String, CodingKey {
            case decisions
            case threadId = "thread_id"
            case pendingId = "pending_id"
        }
    }

    /// `POST /api/agents/{id}/chat/hitl/resume` — `text/event-stream`,
    /// single event name `chunk`, frames identical to the chat WebSocket.
    /// There are no keep-alive comments; a long tool call can leave the
    /// stream silent for minutes, so the resource timeout is generous and
    /// callers treat a broken stream as "reload history", not as a
    /// re-answerable card.
    func hitlResumeStream(
        agentId: String,
        threadId: String,
        decisions: [HitlDecision],
        pendingId: String?
    ) -> AsyncThrowingStream<ServerFrame, Error> {
        let body = HitlResumeBody(threadId: threadId, decisions: decisions, pendingId: pendingId)
        let bodyData = try? JSONEncoder().encode(body)
        let path = APIClient.agentPath(agentId) + "/chat/hitl/resume"
        guard let request = makeRequest(
            method: "POST", path: path, query: [], bodyData: bodyData, anonymous: false
        ) else {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: APIError(
                    status: 0, code: "BAD_URL", message: "服务器地址无效"))
            }
        }
        let streamSession = session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await streamSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError(status: 0, code: "NETWORK", message: "服务器无响应")
                    }
                    await self.handleRenewal(http)
                    if http.statusCode >= 400 {
                        var collected = Data()
                        for try await byte in bytes {
                            collected.append(byte)
                            if collected.count > 64 * 1024 { break }
                        }
                        throw APIError.parse(status: http.statusCode, data: collected)
                    }
                    var dataLines: [String] = []
                    for try await line in bytes.lines {
                        if line.isEmpty {
                            if !dataLines.isEmpty {
                                let payload = dataLines.joined(separator: "\n")
                                dataLines = []
                                if let data = payload.data(using: .utf8) {
                                    continuation.yield(ServerFrame.decode(from: data))
                                }
                            }
                            continue
                        }
                        if line.hasPrefix("data:") {
                            var value = String(line.dropFirst(5))
                            if value.hasPrefix(" ") {
                                value = String(value.dropFirst())
                            }
                            dataLines.append(value)
                        }
                        // `event:` and comment lines need no handling.
                    }
                    if !dataLines.isEmpty {
                        let payload = dataLines.joined(separator: "\n")
                        if let data = payload.data(using: .utf8) {
                            continuation.yield(ServerFrame.decode(from: data))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

import Foundation
import Network

struct ServerLogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let message: String
}

final class NASServer {
    private let storage: StorageManager
    private let auth: AuthManager
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.local.ipadnas.server", qos: .userInitiated)
    private let maxUploadBytes = 512 * 1024 * 1024 // 512 MB per in-memory request in MVP Phase 1

    private var activeConnections = 0
    private let stateLock = NSLock()

    var onLog: ((String) -> Void)?
    var onStateChange: ((Bool, Int) -> Void)?
    var onActiveConnectionsChange: ((Int) -> Void)?

    private(set) var isRunning = false
    private(set) var port: UInt16 = 8080

    init(storage: StorageManager, auth: AuthManager) {
        self.storage = storage
        self.auth = auth
    }

    func start(port: UInt16 = 8080) throws {
        stop()
        self.port = port

        let nwPort = NWEndpoint.Port(rawValue: port) ?? 8080
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: "iPadNAS", type: "_http._tcp")

        listener.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.isRunning = true
                self.log("서버 시작됨 (포트 \(port), Bonjour: iPadNAS._http._tcp)")
                self.onStateChange?(true, Int(port))
            case .failed(let error):
                self.isRunning = false
                self.log("서버 오류: \(error.localizedDescription)")
                self.onStateChange?(false, Int(port))
            case .cancelled:
                self.isRunning = false
                self.log("서버 중지됨")
                self.onStateChange?(false, Int(port))
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }

        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        onStateChange?(false, Int(port))
    }

    private func log(_ message: String) {
        onLog?(message)
    }

    private func adjustConnections(_ delta: Int) {
        stateLock.lock()
        activeConnections = max(0, activeConnections + delta)
        let snapshot = activeConnections
        stateLock.unlock()
        onActiveConnectionsChange?(snapshot)
    }

    // MARK: - Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        adjustConnections(1)
        connection.start(queue: queue)

        var buffer = Data()
        var headerEndIndex: Data.Index?
        var expectedContentLength = 0
        let headerSeparator = Data("\r\n\r\n".utf8)

        func readNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
                guard let self = self else {
                    connection.cancel()
                    return
                }

                if let error = error {
                    self.log("연결 오류: \(error.localizedDescription)")
                    self.finish(connection)
                    return
                }

                if let data = data, !data.isEmpty {
                    buffer.append(data)
                }

                if headerEndIndex == nil, let range = buffer.range(of: headerSeparator) {
                    headerEndIndex = range.upperBound
                    let headerData = buffer[..<range.lowerBound]
                    if let headerText = String(data: headerData, encoding: .utf8) {
                        for line in headerText.components(separatedBy: "\r\n") {
                            let lower = line.lowercased()
                            if lower.hasPrefix("content-length:") {
                                let value = lower.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                                expectedContentLength = Int(value) ?? 0
                                break
                            }
                        }
                    }

                    if expectedContentLength > self.maxUploadBytes {
                        let resp = HTTPResponse.error("MVP 1단계에서는 요청당 최대 512MB까지 업로드할 수 있습니다.", status: 413, reason: "Payload Too Large")
                        self.send(response: resp, on: connection)
                        return
                    }
                }

                if let bodyStart = headerEndIndex {
                    let receivedBodyBytes = buffer.count - bodyStart
                    if receivedBodyBytes >= expectedContentLength || isComplete {
                        let headerRange = buffer.startIndex..<(bodyStart - headerSeparator.count)
                        let headerData = Data(buffer[headerRange])
                        let bodyEnd = min(buffer.count, bodyStart + expectedContentLength)
                        let bodyData = Data(buffer[bodyStart..<bodyEnd])

                        if let request = HTTPRequest.parse(headerData: headerData, bodyData: bodyData) {
                            let clientKey = self.clientIdentifier(for: connection, request: request)
                            self.route(request: request, clientKey: clientKey, connection: connection)
                        } else {
                            self.send(response: HTTPResponse.error("잘못된 HTTP 요청", status: 400), on: connection)
                        }
                        return
                    }
                } else if isComplete {
                    self.finish(connection)
                    return
                }

                readNext()
            }
        }

        readNext()
    }

    private func clientIdentifier(for connection: NWConnection, request: HTTPRequest) -> String {
        if let cfIP = request.header("cf-connecting-ip"), !cfIP.isEmpty {
            return cfIP
        }
        return String(describing: connection.endpoint)
    }

    // MARK: - Routing

    private func route(request: HTTPRequest, clientKey: String, connection: NWConnection) {
        if request.method == "OPTIONS" {
            let resp = HTTPResponse(statusCode: 204, reason: "No Content", headers: [
                "Allow": "GET, POST, PATCH, DELETE, OPTIONS"
            ], body: Data())
            send(response: resp, on: connection)
            return
        }

        // Public Auth endpoints
        if request.path == "/api/auth/login" && request.method == "POST" {
            handleLogin(request, clientKey: clientKey, connection: connection)
            return
        }
        if request.path == "/api/auth/logout" && request.method == "POST" {
            let token = request.cookies["ipadnas_session"]
            auth.revokeSession(token)
            let resp = HTTPResponse.json(["ok": true], extraHeaders: [
                "Set-Cookie": "ipadnas_session=; HttpOnly; SameSite=Lax; Path=/; Max-Age=0"
            ])
            send(response: resp, on: connection)
            return
        }
        if request.path == "/api/auth/me" && request.method == "GET" {
            let authenticated = isAuthenticated(request)
            send(response: HTTPResponse.json([
                "authenticated": authenticated,
                "passwordConfigured": auth.isPasswordConfigured
            ]), on: connection)
            return
        }

        // Protected API endpoints
        if request.path.hasPrefix("/api/") {
            guard auth.isPasswordConfigured else {
                send(response: HTTPResponse.error("먼저 아이패드 앱에서 관리자 비밀번호를 설정해 주세요.", status: 403, reason: "Forbidden"), on: connection)
                return
            }
            guard isAuthenticated(request) else {
                send(response: HTTPResponse.error("로그인이 필요합니다.", status: 401, reason: "Unauthorized"), on: connection)
                return
            }

            switch (request.method, request.path) {
            case ("GET", "/api/status"):
                let stats = storage.storageStats()
                send(response: HTTPResponse.json(stats), on: connection)

            case ("GET", "/api/files"):
                let path = request.queryItems["path"] ?? ""
                do {
                    let items = try storage.listDirectory(at: path)
                    send(response: HTTPResponse.json(["path": storage.normalizeRelativePath(path), "items": items]), on: connection)
                } catch {
                    send(response: HTTPResponse.error(error.localizedDescription, status: 404, reason: "Not Found"), on: connection)
                }

            case ("GET", "/api/search"):
                let q = request.queryItems["q"] ?? ""
                let items = storage.search(query: q)
                send(response: HTTPResponse.json(["query": q, "items": items]), on: connection)

            case ("POST", "/api/folders"):
                handleCreateFolder(request, connection: connection)

            case ("POST", "/api/upload"):
                handleUpload(request, connection: connection)

            case ("GET", "/api/file"):
                handleDownloadOrStream(request, connection: connection)

            case ("PATCH", "/api/file/rename"):
                handleRename(request, connection: connection)

            case ("PATCH", "/api/file/move"):
                handleMove(request, connection: connection)

            case ("DELETE", "/api/file"):
                handleMoveToTrash(request, connection: connection)

            case ("GET", "/api/trash"):
                send(response: HTTPResponse.json(["items": storage.listTrash()]), on: connection)

            case ("POST", "/api/trash/restore"):
                handleRestoreTrash(request, connection: connection)

            case ("DELETE", "/api/trash"):
                handleDeleteTrashItem(request, connection: connection)

            case ("POST", "/api/trash/empty"):
                do {
                    try storage.emptyTrash()
                    log("휴지통 비우기 완료")
                    send(response: HTTPResponse.json(["ok": true]), on: connection)
                } catch {
                    send(response: HTTPResponse.error(error.localizedDescription, status: 500), on: connection)
                }

            default:
                send(response: HTTPResponse.error("존재하지 않는 API 경로입니다.", status: 404, reason: "Not Found"), on: connection)
            }
            return
        }

        // Static Web UI
        serveStaticWebUI(path: request.path, connection: connection)
    }

    private func isAuthenticated(_ request: HTTPRequest) -> Bool {
        if let token = request.cookies["ipadnas_session"], auth.validateSession(token) {
            return true
        }
        if let authHeader = request.header("authorization"),
           authHeader.lowercased().hasPrefix("bearer ") {
            let token = String(authHeader.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            return auth.validateSession(token)
        }
        return false
    }

    // MARK: - API Handlers

    private func handleLogin(_ request: HTTPRequest, clientKey: String, connection: NWConnection) {
        struct LoginPayload: Decodable { let password: String }
        guard auth.isPasswordConfigured else {
            send(response: HTTPResponse.error("먼저 아이패드 앱에서 비밀번호를 설정하세요.", status: 403), on: connection)
            return
        }
        guard let payload = try? JSONDecoder().decode(LoginPayload.self, from: request.body) else {
            send(response: HTTPResponse.error("비밀번호 형식이 올바르지 않습니다.", status: 400), on: connection)
            return
        }

        let result = auth.verifyPassword(payload.password, clientKey: clientKey)
        if result.ok {
            let token = auth.createSession()
            log("로그인 성공 (\(clientKey))")
            let cookie = "ipadnas_session=\(token); HttpOnly; SameSite=Lax; Path=/; Max-Age=\(60 * 60 * 24 * 30)"
            send(response: HTTPResponse.json(["ok": true, "token": token], extraHeaders: ["Set-Cookie": cookie]), on: connection)
        } else if let retry = result.retryAfter {
            log("로그인 차단 (\(clientKey), \(retry)초)")
            send(response: HTTPResponse.error("시도 횟수 초과. \(retry)초 후 다시 시도해 주세요.", status: 429, reason: "Too Many Requests"), on: connection)
        } else {
            log("로그인 실패 (\(clientKey))")
            send(response: HTTPResponse.error("비밀번호가 일치하지 않습니다.", status: 401, reason: "Unauthorized"), on: connection)
        }
    }

    private func handleCreateFolder(_ request: HTTPRequest, connection: NWConnection) {
        struct FolderPayload: Decodable { let path: String?; let name: String }
        guard let payload = try? JSONDecoder().decode(FolderPayload.self, from: request.body) else {
            send(response: HTTPResponse.error("요청 본문이 올바르지 않습니다.", status: 400), on: connection)
            return
        }
        do {
            let item = try storage.createFolder(at: payload.path ?? "", name: payload.name)
            log("폴더 생성: /\(item.path)")
            send(response: HTTPResponse.json(item, status: 201, reason: "Created"), on: connection)
        } catch {
            send(response: HTTPResponse.error(error.localizedDescription, status: 400), on: connection)
        }
    }

    private func handleUpload(_ request: HTTPRequest, connection: NWConnection) {
        let dirPath = request.queryItems["path"] ?? ""
        let rawName = request.queryItems["filename"] ?? request.header("x-file-name") ?? "upload.bin"
        let fileName = rawName.removingPercentEncoding ?? rawName
        do {
            let item = try storage.saveUploadedFile(directoryPath: dirPath, fileName: fileName, data: request.body)
            log("업로드 완료: /\(item.path) (\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)))")
            send(response: HTTPResponse.json(item, status: 201, reason: "Created"), on: connection)
        } catch {
            send(response: HTTPResponse.error(error.localizedDescription, status: 500), on: connection)
        }
    }

    private func handleRename(_ request: HTTPRequest, connection: NWConnection) {
        struct RenamePayload: Decodable { let path: String; let newName: String }
        guard let payload = try? JSONDecoder().decode(RenamePayload.self, from: request.body) else {
            send(response: HTTPResponse.error("요청 본문이 올바르지 않습니다.", status: 400), on: connection)
            return
        }
        do {
            let item = try storage.rename(path: payload.path, newName: payload.newName)
            log("이름 변경: /\(payload.path) → /\(item.path)")
            send(response: HTTPResponse.json(item), on: connection)
        } catch {
            send(response: HTTPResponse.error(error.localizedDescription, status: 400), on: connection)
        }
    }

    private func handleMove(_ request: HTTPRequest, connection: NWConnection) {
        struct MovePayload: Decodable { let from: String; let to: String }
        guard let payload = try? JSONDecoder().decode(MovePayload.self, from: request.body) else {
            send(response: HTTPResponse.error("요청 본문이 올바르지 않습니다.", status: 400), on: connection)
            return
        }
        do {
            let item = try storage.move(from: payload.from, to: payload.to)
            log("이동: /\(payload.from) → /\(item.path)")
            send(response: HTTPResponse.json(item), on: connection)
        } catch {
            send(response: HTTPResponse.error(error.localizedDescription, status: 400), on: connection)
        }
    }

    private func handleMoveToTrash(_ request: HTTPRequest, connection: NWConnection) {
        let path = request.queryItems["path"] ?? ""
        do {
            let entry = try storage.moveToTrash(path: path)
            log("휴지통 이동: /\(entry.originalPath)")
            send(response: HTTPResponse.json(entry), on: connection)
        } catch {
            send(response: HTTPResponse.error(error.localizedDescription, status: 400), on: connection)
        }
    }

    private func handleRestoreTrash(_ request: HTTPRequest, connection: NWConnection) {
        struct RestorePayload: Decodable { let id: String }
        guard let payload = try? JSONDecoder().decode(RestorePayload.self, from: request.body) else {
            send(response: HTTPResponse.error("요청 본문이 올바르지 않습니다.", status: 400), on: connection)
            return
        }
        do {
            let item = try storage.restoreFromTrash(id: payload.id)
            log("복원: /\(item.path)")
            send(response: HTTPResponse.json(item), on: connection)
        } catch {
            send(response: HTTPResponse.error(error.localizedDescription, status: 400), on: connection)
        }
    }

    private func handleDeleteTrashItem(_ request: HTTPRequest, connection: NWConnection) {
        guard let id = request.queryItems["id"], !id.isEmpty else {
            send(response: HTTPResponse.error("id가 필요합니다.", status: 400), on: connection)
            return
        }
        do {
            try storage.deleteTrashItem(id: id)
            log("영구 삭제: \(id)")
            send(response: HTTPResponse.json(["ok": true]), on: connection)
        } catch {
            send(response: HTTPResponse.error(error.localizedDescription, status: 500), on: connection)
        }
    }

    // MARK: - File Streaming (HTTP Range support)

    private func handleDownloadOrStream(_ request: HTTPRequest, connection: NWConnection) {
        let rawPath = request.queryItems["path"] ?? ""
        let isDownload = request.queryItems["download"] == "1"

        guard let fileURL = try? storage.resolveURL(for: rawPath),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            send(response: HTTPResponse.error("파일을 찾을 수 없습니다.", status: 404, reason: "Not Found"), on: connection)
            return
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attrs?[.size] as? Int64) ?? 0
        let mimeType = MimeTypes.forURL(fileURL)
        let encodedName = fileURL.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "file"

        var start: Int64 = 0
        var end: Int64 = max(0, fileSize - 1)
        var statusCode = 200
        var reason = "OK"

        var headers: [String: String] = [
            "Content-Type": mimeType,
            "Accept-Ranges": "bytes",
            "Content-Disposition": isDownload ? "attachment; filename*=UTF-8''\(encodedName)" : "inline; filename*=UTF-8''\(encodedName)"
        ]

        if let rangeHeader = request.header("range"),
           rangeHeader.hasPrefix("bytes="),
           fileSize > 0 {
            let spec = rangeHeader.dropFirst("bytes=".count).split(separator: "-", maxSplits: 1)
            if let s = Int64(spec[0]) {
                start = max(0, min(s, fileSize - 1))
                if spec.count > 1, let e = Int64(spec[1]) {
                    end = max(start, min(e, fileSize - 1))
                }
                statusCode = 206
                reason = "Partial Content"
                headers["Content-Range"] = "bytes \(start)-\(end)/\(fileSize)"
            }
        }

        let length = fileSize == 0 ? 0 : (end - start + 1)
        let resp = HTTPResponse(statusCode: statusCode, reason: reason, headers: headers, body: Data())
        let headerData = resp.serializeHeaders(contentLength: length)

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            send(response: HTTPResponse.error("파일을 열 수 없습니다.", status: 500), on: connection)
            return
        }

        connection.send(content: headerData, completion: .contentProcessed { [weak self] error in
            if error != nil || length == 0 {
                try? handle.close()
                self?.finish(connection)
                return
            }
            self?.streamFile(handle: handle, offset: start, remaining: length, on: connection)
        })
    }

    private func streamFile(handle: FileHandle, offset: Int64, remaining: Int64, on connection: NWConnection) {
        let chunkSize = 256 * 1024
        var currentOffset = offset
        var bytesLeft = remaining

        func sendNextChunk() {
            if bytesLeft <= 0 {
                try? handle.close()
                self.finish(connection)
                return
            }
            let toRead = Int(min(Int64(chunkSize), bytesLeft))
            do {
                try handle.seek(toOffset: UInt64(currentOffset))
                let data = try handle.read(upToCount: toRead) ?? Data()
                if data.isEmpty {
                    try? handle.close()
                    self.finish(connection)
                    return
                }
                currentOffset += Int64(data.count)
                bytesLeft -= Int64(data.count)
                connection.send(content: data, completion: .contentProcessed { error in
                    if error != nil {
                        try? handle.close()
                        self.finish(connection)
                    } else {
                        sendNextChunk()
                    }
                })
            } catch {
                try? handle.close()
                self.finish(connection)
            }
        }

        sendNextChunk()
    }

    // MARK: - Static Web UI

    private func serveStaticWebUI(path: String, connection: NWConnection) {
        let cleanPath: String
        if path == "/" || path.isEmpty {
            cleanPath = "index.html"
        } else {
            cleanPath = String(path.dropFirst())
        }

        if cleanPath.contains("..") {
            send(response: HTTPResponse.error("잘못된 경로", status: 400), on: connection)
            return
        }

        let resourceURL = Bundle.main.resourceURL?
            .appendingPathComponent("WebUI")
            .appendingPathComponent(cleanPath)

        guard let url = resourceURL,
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            // SPA fallback to index.html
            if let fallbackURL = Bundle.main.resourceURL?.appendingPathComponent("WebUI/index.html"),
               let fallbackData = try? Data(contentsOf: fallbackURL) {
                let resp = HTTPResponse(statusCode: 200, reason: "OK", headers: [
                    "Content-Type": "text/html; charset=utf-8",
                    "Cache-Control": "no-cache"
                ], body: fallbackData)
                send(response: resp, on: connection)
                return
            }
            send(response: HTTPResponse.text("WebUI resources not found", status: 404, reason: "Not Found"), on: connection)
            return
        }

        let mime = MimeTypes.forURL(url)
        let resp = HTTPResponse(statusCode: 200, reason: "OK", headers: [
            "Content-Type": mime,
            "Cache-Control": "no-cache"
        ], body: data)
        send(response: resp, on: connection)
    }

    private func send(response: HTTPResponse, on connection: NWConnection) {
        var payload = response.serializeHeaders(contentLength: Int64(response.body.count))
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.finish(connection)
        })
    }

    private func finish(_ connection: NWConnection) {
        connection.cancel()
        adjustConnections(-1)
    }
}

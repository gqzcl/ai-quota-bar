import Foundation
import Network
import AIQuotaCore

final class LocalSyncServer {
    static let port: UInt16 = 48921

    typealias SyncHandler = @MainActor (_ provider: ProviderType, _ payloadData: Data) -> (ok: Bool, metricsCount: Int, message: String)
    typealias PollPendingHandler = @MainActor () -> [String]
    typealias HealthInfoHandler = @MainActor () -> [String: Any]

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.local.aiquotabar.syncserver")
    private let onSync: SyncHandler
    private let onPollPending: PollPendingHandler
    private let onHealthInfo: HealthInfoHandler

    init(
        onSync: @escaping SyncHandler,
        onPollPending: @escaping PollPendingHandler = { [] },
        onHealthInfo: @escaping HealthInfoHandler = { [:] }
    ) {
        self.onSync = onSync
        self.onPollPending = onPollPending
        self.onHealthInfo = onHealthInfo
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host("127.0.0.1"),
                port: NWEndpoint.Port(rawValue: Self.port)!
            )
            params.allowLocalEndpointReuse = true

            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            // Silently ignore if port is already occupied
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(connection: connection, buffer: Data())
    }

    private func receiveHTTPRequest(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data = data, !data.isEmpty {
                accumulated.append(data)
            }

            // Cap buffer at 2 MB to avoid unbounded memory usage
            if accumulated.count > 2 * 1024 * 1024 {
                self.sendResponse(connection: connection, status: "413 Payload Too Large", body: #"{"ok":false,"error":"payload_too_large"}"#)
                return
            }

            if let headerRange = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated[..<headerRange.lowerBound]
                let bodyData = accumulated[headerRange.upperBound...]
                let headerString = String(data: headerData, encoding: .utf8) ?? ""
                let contentLength = self.parseContentLength(from: headerString)

                if bodyData.count >= contentLength || isComplete {
                    self.routeRequest(header: headerString, body: Data(bodyData), connection: connection)
                    return
                }
            }

            if isComplete || error != nil {
                connection.cancel()
                return
            }

            self.receiveHTTPRequest(connection: connection, buffer: accumulated)
        }
    }

    private func parseContentLength(from header: String) -> Int {
        for line in header.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return 0
    }

    private func routeRequest(header: String, body: Data, connection: NWConnection) {
        let lines = header.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendResponse(connection: connection, status: "400 Bad Request", body: #"{"ok":false,"error":"bad_request"}"#)
            return
        }
        let tokens = requestLine.split(separator: " ")
        guard tokens.count >= 2 else {
            sendResponse(connection: connection, status: "400 Bad Request", body: #"{"ok":false,"error":"bad_request"}"#)
            return
        }

        let method = String(tokens[0]).uppercased()
        let path = String(tokens[1]).components(separatedBy: "?").first ?? "/"

        if method == "OPTIONS" {
            sendResponse(connection: connection, status: "204 No Content", body: "")
            return
        }

        if method == "GET" && path == "/health" {
            Task { @MainActor in
                let statusInfo = self.onHealthInfo()
                var respObj: [String: Any] = [
                    "ok": true,
                    "app": "AI Quota Bar",
                    "port": Self.port
                ]
                if !statusInfo.isEmpty {
                    respObj["statusItem"] = statusInfo
                }
                let fallback = #"{"ok":true,"app":"AI Quota Bar","port":\#(Self.port)}"#
                let respData = (try? JSONSerialization.data(withJSONObject: respObj)) ?? Data(fallback.utf8)
                let respStr = String(data: respData, encoding: .utf8) ?? fallback
                self.sendResponse(connection: connection, status: "200 OK", body: respStr)
            }
            return
        }

        if method == "GET" && path == "/pending-refresh" {
            Task { @MainActor in
                let providers = self.onPollPending()
                let respObj: [String: Any] = ["ok": true, "providers": providers]
                let respData = (try? JSONSerialization.data(withJSONObject: respObj)) ?? Data(#"{"ok":true,"providers":[]}"#.utf8)
                let respStr = String(data: respData, encoding: .utf8) ?? #"{"ok":true,"providers":[]}"#
                self.sendResponse(connection: connection, status: "200 OK", body: respStr)
            }
            return
        }

        if method == "POST" && path == "/sync" {
            guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let providerRaw = json["provider"] as? String,
                  let provider = ProviderType(rawValue: providerRaw),
                  let payloadObj = json["payload"],
                  let payloadData = try? JSONSerialization.data(withJSONObject: payloadObj) else {
                sendResponse(connection: connection, status: "400 Bad Request", body: #"{"ok":false,"error":"invalid_sync_payload"}"#)
                return
            }

            Task { @MainActor in
                let result = self.onSync(provider, payloadData)
                let respObj: [String: Any] = [
                    "ok": result.ok,
                    "metricsCount": result.metricsCount,
                    "message": result.message
                ]
                let respData = (try? JSONSerialization.data(withJSONObject: respObj)) ?? Data(#"{"ok":true}"#.utf8)
                let respStr = String(data: respData, encoding: .utf8) ?? #"{"ok":true}"#
                self.sendResponse(connection: connection, status: "200 OK", body: respStr)
            }
            return
        }

        sendResponse(connection: connection, status: "404 Not Found", body: #"{"ok":false,"error":"not_found"}"#)
    }

    private func sendResponse(connection: NWConnection, status: String, body: String) {
        let bodyData = body.data(using: .utf8) ?? Data()
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: application/json; charset=utf-8\r\n"
        header += "Content-Length: \(bodyData.count)\r\n"
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        header += "Access-Control-Allow-Headers: Content-Type\r\n"
        header += "Connection: close\r\n\r\n"

        var payload = header.data(using: .utf8) ?? Data()
        payload.append(bodyData)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

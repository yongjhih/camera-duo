import Foundation
import Network
import CameraDuoCore

/// Live embedded HTTP/1.1 + MCP Streamable HTTP (`POST /mcp`) + In-App MCP Page (`GET /mcp.html`)
/// server running natively inside the iOS app using `Network.framework` (`NWListener`).
///
/// External AI agents (Claude, Cursor, Antigravity, ai-proxy) can connect to:
/// - `POST http://<device-ip>:8790/mcp`      (MCP JSON-RPC 2.0 Service)
/// - `GET  http://<device-ip>:8790/mcp.html` (Compliant WebMCP Page served from app bundle)
/// - `GET  http://<device-ip>:8790/health`   (Health & endpoint discovery)
public final class CameraDuoMCPServer: @unchecked Sendable {
    public let port: UInt16
    public let sessionToken: String
    public let allowLAN: Bool

    private let router: CameraDuoMCPRouter
    private let queue = DispatchQueue(label: "dev.cameraduo.mcp.server", qos: .userInitiated)
    private var listener: NWListener?
    private let onRequestLogged: (@Sendable (String) -> Void)?

    public init(
        handler: any CameraDuoMCPActionHandler,
        port: UInt16 = 8790,
        sessionToken: String,
        allowLAN: Bool = true,
        onRequestLogged: (@Sendable (String) -> Void)? = nil
    ) {
        self.port = port
        self.sessionToken = sessionToken
        self.allowLAN = allowLAN
        self.onRequestLogged = onRequestLogged
        self.router = CameraDuoMCPRouter(
            handler: handler,
            requiredToken: sessionToken,
            allowBiometricWriteUnlock: true,
            webModuleProvider: { filename in
                guard let url = Bundle.main.url(
                    forResource: filename.replacingOccurrences(of: ".mjs", with: ""),
                    withExtension: "mjs",
                    subdirectory: "web"
                ) else {
                    return nil
                }
                return try? Data(contentsOf: url)
            },
            staticFileProvider: { relativePath in
                Self.loadStaticBundleAsset(relativePath: relativePath)
            }
        )
    }

    /// Serves any static MCP Page / WebMCP asset directly from `Bundle.main` via GET
    /// (zero Swift edits needed when adding/updating `mcp.html`, `web/*.mjs`, JSON, CSS, or media files!).
    private static func loadStaticBundleAsset(relativePath: String) -> (data: Data, contentType: String)? {
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, !trimmed.contains(".."),
              let resourceRoot = Bundle.main.resourceURL?.standardizedFileURL else {
            return nil
        }
        let candidate = resourceRoot.appendingPathComponent(trimmed).standardizedFileURL
        guard candidate.path.hasPrefix(resourceRoot.path + "/"),
              let data = try? Data(contentsOf: candidate) else {
            return nil
        }
        let ext = candidate.pathExtension.lowercased()
        let contentType: String
        switch ext {
        case "html", "htm": contentType = "text/html; charset=utf-8"
        case "mjs", "js": contentType = "text/javascript; charset=utf-8"
        case "json": contentType = "application/json; charset=utf-8"
        case "css": contentType = "text/css; charset=utf-8"
        case "svg": contentType = "image/svg+xml"
        case "png": contentType = "image/png"
        case "jpg", "jpeg": contentType = "image/jpeg"
        default: contentType = "application/octet-stream"
        }
        return (data, contentType)
    }

    public private(set) var isListening: Bool = false

    public func start() throws {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if !allowLAN {
            params.requiredInterfaceType = .loopback
        }

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw CameraDuoMCPError.invalidParameter("Invalid port: \(port)")
        }

        let listener = try NWListener(using: params, on: nwPort)
        if allowLAN {
            // Advertising Bonjour `_mcp._tcp` (declared in Info.plist NSBonjourServices) triggers
            // iOS's Local Network Privacy permission dialog so incoming Wi-Fi LAN connections to port 8790
            // are allowed instead of silently dropped by iOS!
            listener.service = NWListener.Service(name: "CameraDuo", type: "_mcp._tcp")
        }
        listener.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .ready:
                self?.isListening = true
            case .failed, .cancelled:
                self?.isListening = false
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        isListening = false
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveBuffer(on: connection, accumulated: Data())
    }

    private func receiveBuffer(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var buffer = accumulated
            if let content {
                buffer.append(content)
            }

            let remoteAddress = Self.extractRemoteAddress(from: connection.endpoint)
            if let request = MCPHTTPRequest.parse(buffer, remoteAddress: remoteAddress) {
                let router = self.router
                let logger = self.onRequestLogged
                Task {
                    let response = await router.handleHTTP(request)
                    logger?("\(request.method) \(request.path) -> \(response.statusCode)")
                    let wire = response.serialize()
                    connection.send(content: wire, completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }
            } else if isComplete || buffer.count > 262_144 {
                let bad = MCPHTTPResponse(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    body: Data("{\"error\":\"Malformed HTTP request\"}".utf8)
                )
                connection.send(content: bad.serialize(), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            } else {
                self.receiveBuffer(on: connection, accumulated: buffer)
            }
        }
    }

    private static func extractRemoteAddress(from endpoint: NWEndpoint) -> String? {
        if case .hostPort(let host, _) = endpoint {
            let raw = "\(host)"
            // Strip IPv6 scope IDs like %en0 if present
            if let pct = raw.firstIndex(of: "%") {
                return String(raw[..<pct])
            }
            return raw
        }
        return nil
    }

    /// Resolves the active Wi-Fi (`en0`) IPv4 address for LAN MCP connections, falling back to `127.0.0.1`.
    public static func localIPv4Address(preferLAN: Bool) -> String {
        guard preferLAN else { return "127.0.0.1" }
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "127.0.0.1"
        }
        defer { freeifaddrs(ifaddr) }

        var candidate: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    ) == 0 {
                        candidate = String(cString: hostname)
                        if name == "en0" { break }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return candidate ?? "127.0.0.1"
    }

    public static func generateSessionToken() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "sp_\(raw.prefix(24))"
    }
}

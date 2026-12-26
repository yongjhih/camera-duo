import Foundation
import Network
import Security
import CameraDuoCore

/// Live embedded HTTP/1.1 + Self-Signed HTTPS (TLS 1.2/1.3) + MCP Streamable HTTP (`POST /mcp`)
/// + In-App MCP Page (`GET /mcp.html`) + Web Remote (`GET /app`) server running natively inside
/// the iOS app using `Network.framework` (`NWListener`).
///
/// Dual-stack listeners:
/// - **HTTP (`8790`)**: Kept open for frictionless LAN discovery, Bonjour `_mcp._tcp`, and Chrome Local Network Access.
/// - **Self-Signed HTTPS (`8791`)**: Optional TLS 1.2+ listener backed by a Keychain-resident ECDSA P-256 X.509v3
///   certificate (SAN includes `localhost`, `CameraDuo.local`, `127.0.0.1`, `::1`, and the iPhone's current LAN IP).
public final class CameraDuoMCPServer: @unchecked Sendable {
    public let port: UInt16
    public let httpsPort: UInt16?
    public let sessionToken: String
    public let allowLAN: Bool

    private var router: CameraDuoMCPRouter!
    private let queue = DispatchQueue(label: "dev.cameraduo.mcp.server", qos: .userInitiated)
    private var listener: NWListener?
    private var httpsListener: NWListener?
    private var listenerGeneration: Int = 0
    private let certLock = NSLock()
    private var activeCertificate: SelfSignedTLSCertificate?
    private let onRequestLogged: (@Sendable (String) -> Void)?

    private static let keyTag = Data("dev.cameraduo.mcp.https.ecdsa.p256".utf8)
    private static let certLabel = "Camera Duo Local HTTPS"
    private static let certIPDefaultsKey = "cameraduo.mcp.https.certIP"
    private static let certDERDefaultsKey = "cameraduo.mcp.https.certDER"

    public init(
        handler: any CameraDuoMCPActionHandler,
        port: UInt16 = 8790,
        httpsPort: UInt16? = 8791,
        sessionToken: String,
        allowLAN: Bool = true,
        onRequestLogged: (@Sendable (String) -> Void)? = nil
    ) {
        self.port = port
        self.httpsPort = httpsPort
        self.sessionToken = sessionToken
        self.allowLAN = allowLAN
        self.onRequestLogged = onRequestLogged
        self.router = CameraDuoMCPRouter(
            handler: handler,
            requiredToken: sessionToken,
            allowBiometricWriteUnlock: true,
            httpsPort: httpsPort,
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
            },
            tlsCertificateProvider: { [weak self] in
                self?.currentCertificate()
            }
        )
    }

    private func currentCertificate() -> SelfSignedTLSCertificate? {
        certLock.lock()
        defer { certLock.unlock() }
        return activeCertificate
    }

    private func setCurrentCertificate(_ cert: SelfSignedTLSCertificate?) {
        certLock.lock()
        activeCertificate = cert
        certLock.unlock()
    }

    /// Serves any static MCP Page / WebMCP asset directly from `Bundle.main` via GET
    /// (zero Swift edits needed when adding/updating `mcp.html`, `app/index.html`, `web/*.mjs`, JSON, CSS, or media files!).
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
    public private(set) var isHTTPSListening: Bool = false

    public func start() throws {
        stop()

        // 1. Primary HTTP listener (8790) for LAN discovery & Bonjour `_mcp._tcp`
        let httpParams = NWParameters.tcp
        httpParams.allowLocalEndpointReuse = true
        if !allowLAN {
            httpParams.requiredInterfaceType = .loopback
        }

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw CameraDuoMCPError.invalidParameter("Invalid port: \(port)")
        }

        let listener = try NWListener(using: httpParams, on: nwPort)
        if allowLAN {
            // Advertising Bonjour `_mcp._tcp` (declared in Info.plist NSBonjourServices) triggers
            // iOS's Local Network Privacy permission dialog so incoming Wi-Fi LAN connections are allowed.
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
            self?.handleConnection(connection, scheme: "HTTP")
        }
        listener.start(queue: queue)
        self.listener = listener

        // 2. Secondary Self-Signed HTTPS listener (8791) with auto-retry on transient EADDRINUSE / resume
        if let httpsPort {
            let gen = listenerGeneration
            startHTTPSListener(on: httpsPort, generation: gen, attempt: 1)
        }
    }

    private func startHTTPSListener(on port: UInt16, generation: Int, attempt: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let lanIP = Self.localIPv4Address(preferLAN: allowLAN)
        do {
            let (identity, cert) = try Self.loadOrCreateSelfSignedIdentity(forIP: lanIP)
            setCurrentCertificate(cert)

            guard let secIdentity = sec_identity_create(identity) else {
                onRequestLogged?("HTTPS:\(port) skipped (sec_identity_create failed)")
                return
            }

            let tlsOptions = NWProtocolTLS.Options()
            let secOpts = tlsOptions.securityProtocolOptions
            sec_protocol_options_set_local_identity(secOpts, secIdentity)
            sec_protocol_options_set_min_tls_protocol_version(secOpts, .TLSv12)

            let tcpOptions = NWProtocolTCP.Options()
            let httpsParams = NWParameters(tls: tlsOptions, tcp: tcpOptions)
            httpsParams.allowLocalEndpointReuse = true
            if !allowLAN {
                httpsParams.requiredInterfaceType = .loopback
            }

            let tlsListener = try NWListener(using: httpsParams, on: nwPort)
            tlsListener.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                switch newState {
                case .ready:
                    self.isHTTPSListening = true
                    self.onRequestLogged?("HTTPS:\(port) ready (self-signed TLS for \(lanIP))")
                case .failed(let err):
                    self.isHTTPSListening = false
                    self.onRequestLogged?("HTTPS:\(port) failed (attempt \(attempt)): \(err.localizedDescription)")
                    if generation == self.listenerGeneration, attempt < 4 {
                        tlsListener.cancel()
                        self.queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            guard let self, generation == self.listenerGeneration else { return }
                            self.startHTTPSListener(on: port, generation: generation, attempt: attempt + 1)
                        }
                    }
                case .cancelled:
                    self.isHTTPSListening = false
                default:
                    break
                }
            }
            tlsListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection, scheme: "HTTPS")
            }
            tlsListener.start(queue: queue)
            self.httpsListener = tlsListener
        } catch {
            isHTTPSListening = false
            onRequestLogged?("HTTPS:\(port) setup error: \(error.localizedDescription)")
        }
    }

    public func stop() {
        listenerGeneration += 1
        isListening = false
        isHTTPSListening = false
        listener?.cancel()
        listener = nil
        httpsListener?.cancel()
        httpsListener = nil
    }

    private func handleConnection(_ connection: NWConnection, scheme: String) {
        connection.start(queue: queue)
        receiveBuffer(on: connection, accumulated: Data(), scheme: scheme)
    }

    private func receiveBuffer(on connection: NWConnection, accumulated: Data, scheme: String) {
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
                let router = self.router!
                let logger = self.onRequestLogged
                Task {
                    let response = await router.handleHTTP(request)
                    logger?("[\(scheme)] \(request.method) \(request.path) -> \(response.statusCode)")
                    let wire = response.serialize()
                    // Use `.finalMessage` + `isComplete: true` so NWProtocolTLS flushes every
                    // encrypted record and sends TLS close_notify + TCP FIN cleanly on large
                    // responses (e.g., 760 KB single-file /app bundle) without truncating!
                    connection.send(
                        content: wire,
                        contentContext: .finalMessage,
                        isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
                            self?.queue.asyncAfter(deadline: .now() + 0.4) {
                                connection.cancel()
                            }
                        }
                    )
                }
            } else if isComplete || buffer.count > 262_144 {
                let bad = MCPHTTPResponse(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    body: Data("{\"error\":\"Malformed HTTP request\"}".utf8)
                )
                connection.send(
                    content: bad.serialize(),
                    contentContext: .finalMessage,
                    isComplete: true,
                    completion: .contentProcessed { [weak self] _ in
                        self?.queue.asyncAfter(deadline: .now() + 0.2) {
                            connection.cancel()
                        }
                    }
                )
            } else {
                self.receiveBuffer(on: connection, accumulated: buffer, scheme: scheme)
            }
        }
    }

    // MARK: - Keychain-Resident Self-Signed TLS Identity

    private static func loadOrCreateSelfSignedIdentity(forIP lanIP: String) throws -> (SecIdentity, SelfSignedTLSCertificate) {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: certIPDefaultsKey) == lanIP,
           let cachedDER = defaults.data(forKey: certDERDefaultsKey),
           let existingIdentity = findKeychainIdentity(matchingCertificateDER: cachedDER) {
            let pem = formatPEM(der: cachedDER)
            let cert = SelfSignedTLSCertificate(
                derData: cachedDER,
                pemString: pem,
                commonName: "Camera Duo (\(lanIP))",
                dnsNames: ["localhost", "CameraDuo.local"],
                ipAddresses: Array(Set(["127.0.0.1", "::1", lanIP]))
            )
            return (existingIdentity, cert)
        }

        // Clean previous self-signed key + certificate before generating a fresh identity for the new IP
        SecItemDelete([
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: keyTag
        ] as CFDictionary)
        SecItemDelete([
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: certLabel
        ] as CFDictionary)

        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ] as [String: Any]
        ]

        var cfError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyAttrs as CFDictionary, &cfError) else {
            let msg = cfError?.takeRetainedValue().localizedDescription ?? "Keychain key creation failed"
            throw SelfSignedTLSError.keyGenerationFailed(msg)
        }

        var ips = ["127.0.0.1", "::1"]
        if !ips.contains(lanIP) {
            ips.append(lanIP)
        }
        let cert = try SelfSignedTLSCertificateBuilder.generateCertificate(
            for: privateKey,
            commonName: "Camera Duo (\(lanIP))",
            dnsNames: ["localhost", "CameraDuo.local"],
            ipAddresses: ips,
            validityDays: 365
        )

        guard let secCert = SecCertificateCreateWithData(nil, cert.derData as CFData) else {
            throw SelfSignedTLSError.invalidCertificateDER
        }

        let addCertQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: secCert,
            kSecAttrLabel as String: certLabel,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let addStatus = SecItemAdd(addCertQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
            throw SelfSignedTLSError.keyGenerationFailed("SecItemAdd cert failed (\(addStatus))")
        }

        guard let identity = findKeychainIdentity(matchingCertificateDER: cert.derData) else {
            throw SelfSignedTLSError.keyGenerationFailed("Unable to pair Keychain SecIdentity for self-signed cert")
        }

        defaults.set(lanIP, forKey: certIPDefaultsKey)
        defaults.set(cert.derData, forKey: certDERDefaultsKey)
        return (identity, cert)
    }

    private static func findKeychainIdentity(matchingCertificateDER expectedDER: Data) -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [SecIdentity] else {
            return nil
        }
        for identity in items {
            var certRef: SecCertificate?
            if SecIdentityCopyCertificate(identity, &certRef) == errSecSuccess, let certRef {
                let data = SecCertificateCopyData(certRef) as Data
                if data == expectedDER {
                    return identity
                }
            }
        }
        return nil
    }

    private static func formatPEM(der: Data) -> String {
        let b64 = der.base64EncodedString()
        var lines: [String] = ["-----BEGIN CERTIFICATE-----"]
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let end = b64.index(idx, offsetBy: 64, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[idx..<end]))
            idx = end
        }
        lines.append("-----END CERTIFICATE-----")
        return lines.joined(separator: "\n") + "\n"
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

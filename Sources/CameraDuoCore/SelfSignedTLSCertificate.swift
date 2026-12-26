import Foundation
#if canImport(Security)
import Security
#endif

/// Generated self-signed X.509v3 TLS certificate payload (DER + PEM).
public struct SelfSignedTLSCertificate: Equatable, Sendable {
    public let derData: Data
    public let pemString: String
    public let commonName: String
    public let dnsNames: [String]
    public let ipAddresses: [String]

    public init(
        derData: Data,
        pemString: String,
        commonName: String,
        dnsNames: [String],
        ipAddresses: [String]
    ) {
        self.derData = derData
        self.pemString = pemString
        self.commonName = commonName
        self.dnsNames = dnsNames
        self.ipAddresses = ipAddresses
    }
}

public enum SelfSignedTLSError: Error, LocalizedError {
    case keyGenerationFailed(String)
    case publicKeyExtractionFailed
    case signatureFailed(String)
    case invalidCertificateDER

    public var errorDescription: String? {
        switch self {
        case .keyGenerationFailed(let detail): return "Failed to generate ECDSA P-256 key: \(detail)"
        case .publicKeyExtractionFailed: return "Failed to export ECDSA public key bytes."
        case .signatureFailed(let detail): return "Failed to sign X.509 certificate: \(detail)"
        case .invalidCertificateDER: return "Generated X.509 DER bytes were rejected by SecCertificateCreateWithData."
        }
    }
}

#if canImport(Security)
/// Pure-Swift RFC 5280 X.509v3 ECDSA P-256 self-signed certificate builder.
/// Produces modern browser-compliant SAN certificates (365-day validity, `serverAuth` EKU,
/// `DNS` + `IPv4` + `IPv6` Subject Alternative Names) with zero external dependencies.
public enum SelfSignedTLSCertificateBuilder {

    /// Generates an in-memory ECDSA P-256 key pair and signs a self-signed X.509v3 certificate.
    public static func generateEphemeral(
        commonName: String = "Camera Duo Local HTTPS",
        dnsNames: [String] = ["localhost", "CameraDuo.local"],
        ipAddresses: [String] = ["127.0.0.1", "::1"],
        validityDays: Int = 365
    ) throws -> (privateKey: SecKey, certificate: SelfSignedTLSCertificate) {
        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrIsPermanent as String: false
        ]
        var cfError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyAttrs as CFDictionary, &cfError) else {
            let msg = cfError?.takeRetainedValue().localizedDescription ?? "unknown"
            throw SelfSignedTLSError.keyGenerationFailed(msg)
        }
        let cert = try generateCertificate(
            for: privateKey,
            commonName: commonName,
            dnsNames: dnsNames,
            ipAddresses: ipAddresses,
            validityDays: validityDays
        )
        return (privateKey, cert)
    }

    /// Signs a self-signed X.509v3 certificate for an existing ECDSA P-256 `SecKey`
    /// (such as a Keychain-resident private key for iOS `SecIdentity` pairing).
    public static func generateCertificate(
        for privateKey: SecKey,
        commonName: String = "Camera Duo Local HTTPS",
        dnsNames: [String] = ["localhost", "CameraDuo.local"],
        ipAddresses: [String] = ["127.0.0.1", "::1"],
        validityDays: Int = 365
    ) throws -> SelfSignedTLSCertificate {
        guard let publicKey = SecKeyCopyPublicKey(privateKey),
              let rawPub = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              rawPub.count == 65, rawPub.first == 0x04 else {
            throw SelfSignedTLSError.publicKeyExtractionFailed
        }

        // Clamp validity to <= 397 days so Apple & Chromium TLS leaf limits are always satisfied.
        let clampedDays = max(1, min(397, validityDays))
        let now = Date()
        let notBefore = now.addingTimeInterval(-86_400) // -1 day clock-skew tolerance
        let notAfter = now.addingTimeInterval(TimeInterval(clampedDays * 86_400))

        // Positive 16-byte random serial number
        var serialBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes)
        serialBytes[0] &= 0x7F
        if serialBytes.allSatisfy({ $0 == 0 }) {
            serialBytes[serialBytes.count - 1] = 1
        }

        // OIDs
        let oidECDSAWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02] // 1.2.840.10045.4.3.2
        let oidECPublicKey: [UInt8]     = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]       // 1.2.840.10045.2.1
        let oidPrime256v1: [UInt8]      = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07] // 1.2.840.10045.3.1.7
        let oidCommonName: [UInt8]      = [0x55, 0x04, 0x03]                               // 2.5.4.3
        let oidOrgName: [UInt8]         = [0x55, 0x04, 0x0A]                               // 2.5.4.10
        let oidBasicConstraints: [UInt8] = [0x55, 0x1D, 0x13]                              // 2.5.29.19
        let oidKeyUsage: [UInt8]         = [0x55, 0x1D, 0x0F]                              // 2.5.29.15
        let oidExtKeyUsage: [UInt8]      = [0x55, 0x1D, 0x25]                              // 2.5.29.37
        let oidServerAuth: [UInt8]       = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01] // 1.3.6.1.5.5.7.3.1
        let oidSubjectAltName: [UInt8]   = [0x55, 0x1D, 0x11]                              // 2.5.29.17

        let sigAlgId = derSequence([derOID(oidECDSAWithSHA256)])
        let versionV3 = derExplicitContext(tag: 0, content: derInteger(Data([0x02])))
        let serialDER = derInteger(Data(serialBytes))

        let nameDER = derSequence([
            derSet([derSequence([derOID(oidOrgName), derUTF8String("Camera Duo")])]),
            derSet([derSequence([derOID(oidCommonName), derUTF8String(commonName)])])
        ])

        let validityDER = derSequence([
            derUTCTime(notBefore),
            derUTCTime(notAfter)
        ])

        let spkiDER = derSequence([
            derSequence([derOID(oidECPublicKey), derOID(oidPrime256v1)]),
            derBitString(rawPub, unusedBits: 0)
        ])

        // Extensions
        let basicConstraintsExt = derExtension(
            oid: oidBasicConstraints,
            critical: true,
            value: derSequence([derBoolean(true)])
        )
        // digitalSignature (bit 0 = 0x80) | keyCertSign (bit 5 = 0x04) => 0x84 with 2 unused bits
        let keyUsageExt = derExtension(
            oid: oidKeyUsage,
            critical: true,
            value: derBitString(Data([0x84]), unusedBits: 2)
        )
        let extKeyUsageExt = derExtension(
            oid: oidExtKeyUsage,
            critical: false,
            value: derSequence([derOID(oidServerAuth)])
        )

        var sanEntries: [Data] = []
        var uniqueDNS: [String] = []
        for rawDNS in dnsNames {
            let trimmed = rawDNS.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !uniqueDNS.contains(trimmed) else { continue }
            uniqueDNS.append(trimmed)
            sanEntries.append(derTag(0x82, content: Data(trimmed.utf8)))
        }
        var uniqueIPs: [String] = []
        for rawIP in ipAddresses {
            let trimmed = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !uniqueIPs.contains(trimmed),
                  let ipBytes = encodeIPAddressBytes(trimmed) else {
                continue
            }
            uniqueIPs.append(trimmed)
            sanEntries.append(derTag(0x87, content: ipBytes))
        }
        let sanExt = derExtension(
            oid: oidSubjectAltName,
            critical: false,
            value: derSequence(sanEntries)
        )

        let extensionsDER = derExplicitContext(
            tag: 3,
            content: derSequence([basicConstraintsExt, keyUsageExt, extKeyUsageExt, sanExt])
        )

        let tbsDER = derSequence([
            versionV3,
            serialDER,
            sigAlgId,
            nameDER,
            validityDER,
            nameDER,
            spkiDER,
            extensionsDER
        ])

        var signError: Unmanaged<CFError>?
        guard let sigCF = SecKeyCreateSignature(
            privateKey,
            .ecdsaSignatureMessageX962SHA256,
            tbsDER as CFData,
            &signError
        ) else {
            let msg = signError?.takeRetainedValue().localizedDescription ?? "unknown"
            throw SelfSignedTLSError.signatureFailed(msg)
        }
        let signatureDER = sigCF as Data

        let certDER = derSequence([
            tbsDER,
            sigAlgId,
            derBitString(signatureDER, unusedBits: 0)
        ])

        guard SecCertificateCreateWithData(nil, certDER as CFData) != nil else {
            throw SelfSignedTLSError.invalidCertificateDER
        }

        let pem = formatPEM(derData: certDER)
        return SelfSignedTLSCertificate(
            derData: certDER,
            pemString: pem,
            commonName: commonName,
            dnsNames: uniqueDNS,
            ipAddresses: uniqueIPs
        )
    }

    // MARK: - Minimal ASN.1 DER Helpers

    private static func derLength(_ count: Int) -> Data {
        if count < 0x80 {
            return Data([UInt8(count)])
        }
        var len = count
        var bytes: [UInt8] = []
        while len > 0 {
            bytes.insert(UInt8(len & 0xFF), at: 0)
            len >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    private static func derTag(_ tag: UInt8, content: Data) -> Data {
        var out = Data([tag])
        out.append(derLength(content.count))
        out.append(content)
        return out
    }

    private static func derSequence(_ items: [Data]) -> Data {
        var body = Data()
        for item in items { body.append(item) }
        return derTag(0x30, content: body)
    }

    private static func derSet(_ items: [Data]) -> Data {
        var body = Data()
        for item in items { body.append(item) }
        return derTag(0x31, content: body)
    }

    private static func derExplicitContext(tag: UInt8, content: Data) -> Data {
        derTag(0xA0 | tag, content: content)
    }

    private static func derBoolean(_ value: Bool) -> Data {
        derTag(0x01, content: Data([value ? 0xFF : 0x00]))
    }

    private static func derInteger(_ raw: Data) -> Data {
        var bytes = Array(raw)
        while bytes.count > 1 && bytes[0] == 0x00 && (bytes[1] & 0x80) == 0 {
            bytes.removeFirst()
        }
        if let first = bytes.first, (first & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return derTag(0x02, content: Data(bytes))
    }

    private static func derBitString(_ raw: Data, unusedBits: UInt8) -> Data {
        var body = Data([unusedBits])
        body.append(raw)
        return derTag(0x03, content: body)
    }

    private static func derOctetString(_ raw: Data) -> Data {
        derTag(0x04, content: raw)
    }

    private static func derOID(_ encodedBytes: [UInt8]) -> Data {
        derTag(0x06, content: Data(encodedBytes))
    }

    private static func derUTF8String(_ string: String) -> Data {
        derTag(0x0C, content: Data(string.utf8))
    }

    private static func derUTCTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return derTag(0x17, content: Data(formatter.string(from: date).utf8))
    }

    private static func derExtension(oid: [UInt8], critical: Bool, value: Data) -> Data {
        var parts: [Data] = [derOID(oid)]
        if critical {
            parts.append(derBoolean(true))
        }
        parts.append(derOctetString(value))
        return derSequence(parts)
    }

    private static func encodeIPAddressBytes(_ ip: String) -> Data? {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, ip, &ipv4) == 1 {
            return withUnsafeBytes(of: &ipv4) { Data($0) }
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, ip, &ipv6) == 1 {
            return withUnsafeBytes(of: &ipv6) { Data($0) }
        }
        return nil
    }

    private static func formatPEM(derData: Data) -> String {
        let b64 = derData.base64EncodedString()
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
}
#endif

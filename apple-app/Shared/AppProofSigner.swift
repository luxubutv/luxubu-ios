import Foundation
import CryptoKit

/// Anti-mod X-App-Proof v1 signer shared by LuXuBu TV iOS (app.luxubu.ios) & Apple TV (app.luxubu.tvos).
///
/// Signing key shares (3 XOR-masked 32-byte arrays of SHA-256(secret)) are injected on the ephemeral
/// CI macOS runner from encrypted GitHub Actions Secrets right before `xcodebuild` compiles them
/// into the ARM64 Mach-O binary. Zero raw secrets ever exist in source control or the binary.
public final class AppProofSigner: @unchecked Sendable {
    public static let shared = AppProofSigner()

    #if os(tvOS)
    public static let keyId = "tvos-s1"
    public static let packageName = "app.luxubu.tvos"
    // __LXB_TVOS_SHARES_BEGIN__
    private static let isConfigured = false
    private static let saltA: UInt8 = 1
    private static let saltB: UInt8 = 1
    private static let shareA: [UInt8] = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
    private static let shareB: [UInt8] = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
    private static let shareC: [UInt8] = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
    // __LXB_TVOS_SHARES_END__
    #else
    public static let keyId = "ios-s1"
    public static let packageName = "app.luxubu.ios"
    // __LXB_IOS_SHARES_BEGIN__
    private static let isConfigured = false
    private static let saltA: UInt8 = 1
    private static let saltB: UInt8 = 1
    private static let shareA: [UInt8] = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
    private static let shareB: [UInt8] = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
    private static let shareC: [UInt8] = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
    // __LXB_IOS_SHARES_END__
    #endif

    private static let headerProofNS: NSString = "X-App-Proof"
    private let lock = NSLock()
    private var timeOffsetSec: Int64 = 0
    private let shellHash: String
    private let tampered: Bool

    private init() {
        // Sideload-friendly integrity check: AltStore/TrollStore/Sideloadly may append a team suffix
        // to CFBundleIdentifier, while CFBundleExecutable remains "LuXuBuTV" on unmodified official IPAs.
        let bundleId = (Bundle.main.bundleIdentifier ?? "").lowercased()
        let execName = (Bundle.main.infoDictionary?["CFBundleExecutable"] as? String ?? "").lowercased()
        let looksValid = bundleId.contains("luxubu") || execName.contains("luxubu")
        self.tampered = !looksValid
        let raw = "\(Self.keyId)|\(Self.packageName)|\(BackendClient.appVersionCode)|\(execName)|arm64-v1"
        let digest = SHA256.hash(data: Data(raw.utf8))
        self.shellHash = String(digest.map { String(format: "%02x", $0) }.joined().prefix(24))
    }

    public func syncServerTime(_ serverUnixSec: Int64) {
        guard serverUnixSec >= 1_700_000_000 else { return }
        let localSec = Int64(Date().timeIntervalSince1970)
        lock.lock()
        timeOffsetSec = serverUnixSec - localSec
        lock.unlock()
    }

    public func syncFromResponse(_ response: URLResponse?) {
        guard let http = response as? HTTPURLResponse,
              let raw = http.value(forHTTPHeaderField: "X-Server-Time"),
              let sec = Int64(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        syncServerTime(sec)
    }

    public func sign(request: inout URLRequest, deviceId: String) {
        guard Self.isConfigured, let url = request.url else { return }
        let host = (url.host ?? "").lowercased()
        guard host == BackendClient.primaryHost || host == BackendClient.standbyHost else { return }

        lock.lock()
        let offset = timeOffsetSec
        lock.unlock()

        let ts = Int64(Date().timeIntervalSince1970) + offset
        let method = (request.httpMethod ?? "GET").uppercased()
        let pathname = url.path.isEmpty ? "/" : url.path
        let dev = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ver = BackendClient.appVersionCode
        let prefix = tampered ? "v0" : "v1"

        let canonical = [
            prefix,
            Self.keyId,
            Self.packageName,
            String(ver),
            String(ts),
            method,
            pathname,
            dev,
            shellHash
        ].joined(separator: "|")

        let proof = computeHmacHex(canonical)
        request.setValue(Self.keyId, forHTTPHeaderField: "X-App-Key")
        request.setValue(String(ts), forHTTPHeaderField: "X-App-Ts")
        request.setValue(Self.packageName, forHTTPHeaderField: "X-App-Pkg")
        request.setValue(String(ver), forHTTPHeaderField: "X-App-Ver")
        request.setValue(shellHash, forHTTPHeaderField: "X-App-Shell")
        request.setValue(proof, forHTTPHeaderField: Self.headerProofNS as String)
        if !dev.isEmpty {
            request.setValue(dev, forHTTPHeaderField: "X-Device")
        }
    }

    private func computeHmacHex(_ message: String) -> String {
        var keyBytes = [UInt8](repeating: 0, count: 32)
        defer {
            for i in 0..<32 { keyBytes[i] = 0 }
        }
        for i in 0..<32 {
            let mask = UInt8((i * Int(Self.saltA) + Int(Self.saltB)) & 0xFF)
            keyBytes[i] = Self.shareA[i] ^ Self.shareB[i] ^ Self.shareC[i] ^ mask
        }
        let symKey = SymmetricKey(data: keyBytes)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symKey)
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}

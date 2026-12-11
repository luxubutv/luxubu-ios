import Foundation
import Darwin

/// Rock-solid pure-Swift POSIX BSD loopback HTTP/1.1 media proxy running on 127.0.0.1:<ephemeralPort>.
/// Uses BSD sockets strictly on INADDR_LOOPBACK (127.0.0.1) so it NEVER triggers iOS Local Network
/// Privacy prompts, NEVER stalls on NWListener .waiting states, and uses graceful TCP FIN
/// (shutdown SHUT_WR) instead of abortive RST so AVPlayer (mediaserverd) reads multi-MB segments cleanly.
///
/// Supports:
///  - Lossless Base64URL parameter encoding (immune to &, +, =, %2F, JWTs, TikTok signatures)
///  - MPEG-DASH (.mpd) -> HLS v7 (fMP4) live/VOD transmux + AES-128-CTR ClearKey decryption (On Sports 50fps, HBO, SCTV15, TV360+...)
///  - Custom HTTP headers (Referer, Origin, User-Agent, X-Device, X-Access-Token) + stripping backend auth on 302 redirects
///  - Direct Rap Phim 7 (film4k) resolution + Vietnamese subtitle cleanup ("Phụ đề VN")
///  - Direct Ok.ru highlight adaptive HLS resolution
///  - Automatic fake-PNG / 67-byte PNG stub unwrapping on disguised TS/fMP4 segments
///  - True streaming passthrough for large MP4 / live radio streams + HTTP 206 Byte-Range support
///  - Multi-bitrate HD quality detection & variant filtering for all HLS + DASH players
public final class LocalProxyServer: @unchecked Sendable {
    public static let shared = LocalProxyServer()
    public static let qualitiesDetectedNotification = Notification.Name("app.luxubu.localproxy.qualitiesDetected")

    private let acceptQueue = DispatchQueue(label: "app.luxubu.localproxy.accept", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "app.luxubu.localproxy.io", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()
    private var serverFd: Int32 = -1
    private var boundPort: UInt16 = 0
    private var isAccepting: Bool = false

    private let redirectDelegate = RedirectHeaderDelegate()
    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 16
        cfg.timeoutIntervalForResource = 60
        cfg.httpMaximumConnectionsPerHost = 10
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg, delegate: redirectDelegate, delegateQueue: nil)
    }

    public var port: UInt16 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return boundPort
    }

    public func startIfNeeded() {
        ensureRunning()
    }

    /// Ensures the POSIX 127.0.0.1 listener socket is alive (auto-rebinds cleanly after iOS background suspension).
    public func ensureRunning() {
        stateLock.lock()
        if serverFd >= 0 && boundPort > 0 && isAccepting {
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let ok = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.getsockname(serverFd, saPtr, &len) == 0
                }
            }
            if ok {
                stateLock.unlock()
                return
            }
            Darwin.close(serverFd)
            serverFd = -1
            boundPort = 0
            isAccepting = false
        }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            stateLock.unlock()
            return
        }

        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = 0
        sin.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindOk = withUnsafePointer(to: &sin) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOk == 0, Darwin.listen(fd, 128) == 0 else {
            Darwin.close(fd)
            stateLock.unlock()
            return
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameOk = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(fd, saPtr, &addrLen)
            }
        }
        guard nameOk == 0 else {
            Darwin.close(fd)
            stateLock.unlock()
            return
        }

        let assignedPort = UInt16(bigEndian: boundAddr.sin_port)
        self.serverFd = fd
        self.boundPort = assignedPort
        self.isAccepting = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.runAcceptLoop(listenFd: fd)
        }
    }

    private func runAcceptLoop(listenFd: Int32) {
        while true {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.accept(listenFd, saPtr, &clientLen)
                }
            }
            if clientFd < 0 {
                let err = errno
                if err == EINTR { continue }
                stateLock.lock()
                if self.serverFd == listenFd {
                    Darwin.close(listenFd)
                    self.serverFd = -1
                    self.boundPort = 0
                    self.isAccepting = false
                }
                stateLock.unlock()
                return
            }

            var yes: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var rcvTv = timeval(tv_sec: 15, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &rcvTv, socklen_t(MemoryLayout<timeval>.size))
            var sndTv = timeval(tv_sec: 30, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &sndTv, socklen_t(MemoryLayout<timeval>.size))

            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.handleClientSocket(fd: clientFd)
            }
        }
    }

    // MARK: - Smart Playable URL Builder & Preflight

    public struct PreparedPlayback: Sendable {
        public let url: URL
        public let isDash: Bool
        public let isPlaylistHint: Bool
    }

    /// Resolves the optimal playback URL for AVPlayer:
    /// - DASH / ClearKey (.mpd) -> /proxy/dash-master.m3u8
    /// - Known HLS / backend movie/sport endpoints -> /proxy/master.m3u8
    /// - Direct MP4/AAC/MP3 with no custom headers (e.g., Sports Full Match) -> plays directly via HTTPS
    /// - Ambiguous Tivi URLs (tv360/?id=..., vieon.php?id=..., etc.) -> fast header probe to choose DASH vs HLS vs audio
    public func preparePlayableURL(
        rawUrl: String,
        referer: String = "",
        userAgent: String = "",
        origin: String = "",
        manifestType: String = "",
        clearKeyHex: String = "",
        sessionId: String? = nil,
        qualityIndex: Int? = nil
    ) async -> PreparedPlayback? {
        ensureRunning()
        let lower = rawUrl.lowercased()
        let isExplicitDash = manifestType.lowercased() == "mpd"
            || manifestType.lowercased() == "dash"
            || !clearKeyHex.isEmpty
            || lower.contains(".mpd")
            || lower.contains("/mpd.php")
            || lower.contains("dash_drm")

        if isExplicitDash {
            guard let u = buildProxyURL(
                route: "/proxy/dash-master.m3u8",
                targetUrl: rawUrl,
                referer: referer,
                userAgent: userAgent,
                origin: origin,
                clearKeyHex: clearKeyHex,
                sessionId: sessionId,
                qualityIndex: qualityIndex
            ) else { return nil }
            return PreparedPlayback(url: u, isDash: true, isPlaylistHint: true)
        }

        let isKnownHls = lower.contains(".m3u8")
            || lower.contains("/getlink/extra-play")
            || lower.contains("/getlink/vsmov-play")
            || lower.contains("/getlink/sport-play")
            || lower.contains("/hl?id=")
            || OkruHighlightResolver.extractOkruId(from: rawUrl) != nil

        if isKnownHls {
            guard let u = buildProxyURL(
                route: "/proxy/master.m3u8",
                targetUrl: rawUrl,
                referer: referer,
                userAgent: userAgent,
                origin: origin,
                sessionId: sessionId,
                qualityIndex: qualityIndex
            ) else { return nil }
            return PreparedPlayback(url: u, isDash: false, isPlaylistHint: true)
        }

        // Direct progressive MP4/MOV/M4V/MP3/AAC (e.g., Sports Full Match MP4):
        // Avoid buffering multi-GB files in local proxy RAM; let AVPlayer stream & byte-range seek directly!
        let pathNoQuery = URL(string: rawUrl)?.path.lowercased() ?? lower
        let isDirectMediaExt = pathNoQuery.hasSuffix(".mp4")
            || pathNoQuery.hasSuffix(".m4v")
            || pathNoQuery.hasSuffix(".mov")
            || pathNoQuery.hasSuffix(".mp3")
            || pathNoQuery.hasSuffix(".aac")
            || pathNoQuery.hasSuffix(".m4a")
        let hasCustomHeaders = !referer.isEmpty || !origin.isEmpty || !userAgent.isEmpty
        if isDirectMediaExt && !hasCustomHeaders && !BackendClient.isBackendHost(URL(string: rawUrl)?.host) {
            if let direct = URL(string: rawUrl) {
                return PreparedPlayback(url: direct, isDash: false, isPlaylistHint: false)
            }
        }

        // Ambiguous Tivi URLs (e.g. vmttv.dpdns.org/tv360/?id=davinci-hd, vieon.php?id=..., stream.zeno.fm/...)
        // Probe response headers quickly via URLSession.bytes (no full body download!) so AVPlayer gets the exact extension.
        if let probed = await probeAmbiguousStream(rawUrl: rawUrl, referer: referer, userAgent: userAgent, origin: origin) {
            if probed.kind == .dash {
                if let u = buildProxyURL(
                    route: "/proxy/dash-master.m3u8",
                    targetUrl: probed.finalUrl,
                    referer: referer,
                    userAgent: userAgent,
                    origin: origin,
                    clearKeyHex: clearKeyHex,
                    sessionId: sessionId,
                    qualityIndex: qualityIndex
                ) {
                    return PreparedPlayback(url: u, isDash: true, isPlaylistHint: true)
                }
            } else if probed.kind == .hls {
                if let u = buildProxyURL(
                    route: "/proxy/master.m3u8",
                    targetUrl: probed.finalUrl,
                    referer: referer,
                    userAgent: userAgent,
                    origin: origin,
                    sessionId: sessionId,
                    qualityIndex: qualityIndex
                ) {
                    return PreparedPlayback(url: u, isDash: false, isPlaylistHint: true)
                }
            } else if probed.kind == .audioOrMp4 {
                if !hasCustomHeaders, let direct = URL(string: probed.finalUrl) {
                    return PreparedPlayback(url: direct, isDash: false, isPlaylistHint: false)
                }
                if let u = buildProxyURL(
                    route: "/proxy/media",
                    targetUrl: probed.finalUrl,
                    referer: referer,
                    userAgent: userAgent,
                    origin: origin
                ) {
                    return PreparedPlayback(url: u, isDash: false, isPlaylistHint: false)
                }
            }
        }

        // Default fallback: route as HLS master (.m3u8); server also auto-detects DASH <MPD> or raw binary
        guard let u = buildProxyURL(
            route: "/proxy/master.m3u8",
            targetUrl: rawUrl,
            referer: referer,
            userAgent: userAgent,
            origin: origin,
            clearKeyHex: clearKeyHex,
            sessionId: sessionId,
            qualityIndex: qualityIndex
        ) else { return nil }
        return PreparedPlayback(url: u, isDash: false, isPlaylistHint: true)
    }

    private enum ProbedKind { case hls, dash, audioOrMp4, other }

    private func probeAmbiguousStream(rawUrl: String, referer: String, userAgent: String, origin: String) async -> (kind: ProbedKind, finalUrl: String)? {
        guard let url = URL(string: rawUrl) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if !origin.isEmpty { req.setValue(origin, forHTTPHeaderField: "Origin") }
        req.setValue(userAgent.isEmpty ? Film4kResolver.browserUA : userAgent, forHTTPHeaderField: "User-Agent")
        if BackendClient.isBackendHost(url.host) {
            req.setValue(KeychainStore.shared.getOrCreateDeviceId(), forHTTPHeaderField: "X-Device")
            let tok = await BackendClient.shared.currentToken()
            if !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-Access-Token") }
        }
        do {
            let (asyncBytes, resp) = try await session.bytes(for: req)
            let finalUrl = resp.url?.absoluteString ?? rawUrl
            let lowerFinal = finalUrl.lowercased()
            let ct = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""

            if ct.contains("dash+xml") || lowerFinal.contains(".mpd") {
                return (.dash, finalUrl)
            }
            if ct.contains("mpegurl") || lowerFinal.contains(".m3u8") {
                return (.hls, finalUrl)
            }
            if ct.contains("audio/mpeg") || ct.contains("audio/aac") || ct.contains("audio/mp4") || ct.contains("video/mp4") || ct.contains("audio/ogg") {
                return (.audioOrMp4, finalUrl)
            }

            // Sniff first 32 bytes to catch unmarked HLS / MPD
            var headBytes: [UInt8] = []
            headBytes.reserveCapacity(32)
            for try await byte in asyncBytes {
                headBytes.append(byte)
                if headBytes.count >= 32 { break }
            }
            let head = String(bytes: headBytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if head.hasPrefix("#EXTM3U") { return (.hls, finalUrl) }
            if head.contains("<MPD") || head.hasPrefix("<?xml") { return (.dash, finalUrl) }
            return (.other, finalUrl)
        } catch {
            return nil
        }
    }

    public func buildProxyURL(
        route: String? = nil,
        targetUrl: String,
        referer: String = "",
        userAgent: String = "",
        origin: String = "",
        clearKeyHex: String = "",
        dashRepId: String = "",
        trackKey: String = "",
        isPlaylistHint: Bool = false,
        sessionId: String? = nil,
        qualityIndex: Int? = nil
    ) -> URL? {
        ensureRunning()
        let p = self.port
        guard p > 0 else { return URL(string: targetUrl) }

        let pathExt: String
        if let r = route {
            pathExt = r
        } else if isPlaylistHint || targetUrl.lowercased().contains(".m3u8") {
            pathExt = "/proxy/master.m3u8"
        } else {
            let low = targetUrl.lowercased()
            if low.contains(".vtt") { pathExt = "/proxy/sub.vtt" }
            else if low.contains(".mp4") || low.contains(".m4s") { pathExt = "/proxy/seg.mp4" }
            else if low.contains(".ts") { pathExt = "/proxy/seg.ts" }
            else { pathExt = "/proxy/media" }
        }

        var qParts: [String] = ["u=\(Self.b64uEncode(targetUrl))"]
        if !referer.isEmpty { qParts.append("r=\(Self.b64uEncode(referer))") }
        if !userAgent.isEmpty { qParts.append("a=\(Self.b64uEncode(userAgent))") }
        if !origin.isEmpty { qParts.append("o=\(Self.b64uEncode(origin))") }
        if !clearKeyHex.isEmpty { qParts.append("k=\(Self.b64uEncode(clearKeyHex))") }
        if !dashRepId.isEmpty { qParts.append("rep=\(Self.b64uEncode(dashRepId))") }
        if !trackKey.isEmpty { qParts.append("tk=\(Self.b64uEncode(trackKey))") }
        if let sid = sessionId, !sid.isEmpty { qParts.append("sid=\(sid)") }
        if let qi = qualityIndex, qi >= 0 { qParts.append("qi=\(qi)") }

        return URL(string: "http://127.0.0.1:\(p)\(pathExt)?\(qParts.joined(separator: "&"))")
    }

    // MARK: - Client Socket Handling

    private func handleClientSocket(fd: Int32) async {
        defer {
            Darwin.shutdown(fd, SHUT_WR)
            Darwin.close(fd)
        }

        guard let headerStr = await readHttpHeadersAsync(fd: fd) else { return }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else {
            sendPacket(fd: fd, status: 400, statusText: "Bad Request", contentType: "text/plain", body: Data())
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendPacket(fd: fd, status: 400, statusText: "Bad Request", contentType: "text/plain", body: Data())
            return
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var reqHeaders: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                reqHeaders[k] = v
            }
        }

        guard let parsedReq = parseProxyQuery(rawTarget: rawTarget) else {
            sendPacket(fd: fd, status: 404, statusText: "Not Found", contentType: "text/plain", body: Data())
            return
        }

        let path = parsedReq.path
        let targetUrl = parsedReq.targetUrl
        let referer = parsedReq.referer
        let ua = parsedReq.userAgent
        let origin = parsedReq.origin
        let clearKeyHex = parsedReq.clearKeyHex
        let dashRepId = parsedReq.dashRepId
        let trackKey = parsedReq.trackKey
        let sessionId = parsedReq.sessionId
        let qualityIndex = parsedReq.qualityIndex
        let rangeHeader = reqHeaders["range"]

        do {
            // 1. MPEG-DASH Master Playlist -> HLS v7 Master Playlist
            if path == "/proxy/dash-master.m3u8" {
                let mpd = try await fetchAndParseMpd(originalUrl: targetUrl, referer: referer, userAgent: ua, origin: origin, allowCache: false)
                let rawMaster = DashCencBridge.shared.buildMasterHls(
                    mpd: mpd,
                    mpdOriginalUrl: targetUrl,
                    referer: referer,
                    userAgent: ua,
                    origin: origin,
                    clearKey: clearKeyHex
                ) { repId, _ in
                    self.buildProxyURL(
                        route: "/proxy/dash-media.m3u8",
                        targetUrl: targetUrl,
                        referer: referer,
                        userAgent: ua,
                        origin: origin,
                        clearKeyHex: clearKeyHex,
                        dashRepId: repId
                    )?.absoluteString ?? ""
                }
                let processed = processMasterQualities(manifest: rawMaster, sessionId: sessionId, qualityIndex: qualityIndex)
                let body = Data(processed.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 2. MPEG-DASH Track Media Playlist -> HLS v7 fMP4 Media Playlist
            if path == "/proxy/dash-media.m3u8" {
                let mpd = try await fetchAndParseMpd(originalUrl: targetUrl, referer: referer, userAgent: ua, origin: origin, allowCache: true)
                let rep = mpd.videoReps.first(where: { $0.id == dashRepId })
                    ?? mpd.audioReps.first(where: { $0.id == dashRepId })
                    ?? mpd.videoReps.first
                    ?? mpd.audioReps.first
                guard let rep else {
                    sendPacket(fd: fd, status: 404, statusText: "Not Found", contentType: "text/plain", body: Data("DASH track not found".utf8))
                    return
                }
                let tk = "\(targetUrl)|\(rep.id)"
                let mediaM3u8 = DashCencBridge.shared.buildMediaHls(
                    mpd: mpd,
                    mpdOriginalUrl: targetUrl,
                    rep: rep,
                    makeInitUrl: { initAbs in
                        self.buildProxyURL(
                            route: "/proxy/dash-init.mp4",
                            targetUrl: initAbs,
                            referer: referer,
                            userAgent: ua,
                            origin: origin,
                            clearKeyHex: clearKeyHex,
                            trackKey: tk
                        )?.absoluteString ?? initAbs
                    },
                    makeSegUrl: { segAbs in
                        self.buildProxyURL(
                            route: "/proxy/dash-seg.m4s",
                            targetUrl: segAbs,
                            referer: referer,
                            userAgent: ua,
                            origin: origin,
                            clearKeyHex: clearKeyHex,
                            trackKey: tk
                        )?.absoluteString ?? segAbs
                    }
                )
                let body = Data(mediaM3u8.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 3. MPEG-DASH CENC Init Segment -> Strip encv/enca/sinf/pssh
            if path == "/proxy/dash-init.mp4" {
                let (rawData, httpResp) = try await fetchUpstreamWithRetry(targetUrl: targetUrl, referer: referer, userAgent: ua, origin: origin, rangeHeader: nil)
                guard (200..<300).contains(httpResp.statusCode) else {
                    sendPacket(fd: fd, status: httpResp.statusCode, statusText: "Upstream Error", contentType: "text/plain", body: Data())
                    return
                }
                let dec = DashCencBridge.decryptInitSegment(rawData)
                if !trackKey.isEmpty {
                    DashCencBridge.shared.storeTrackCrypto(trackKey: trackKey, ivSize: dec.ivSize, kidHex: dec.defaultKidHex)
                }
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "video/mp4", extraHeaders: ["Accept-Ranges": "bytes"], body: method == "HEAD" ? Data() : dec.data, explicitContentLength: dec.data.count)
                return
            }

            // 4. MPEG-DASH CENC Media Segment -> Decrypt AES-128-CTR in-place
            if path == "/proxy/dash-seg.m4s" {
                let (rawData, httpResp) = try await fetchUpstreamWithRetry(targetUrl: targetUrl, referer: referer, userAgent: ua, origin: origin, rangeHeader: nil)
                guard (200..<300).contains(httpResp.statusCode) else {
                    sendPacket(fd: fd, status: httpResp.statusCode, statusText: "Upstream Error", contentType: "text/plain", body: Data())
                    return
                }
                var outData = rawData
                if !clearKeyHex.isEmpty {
                    let keyMap = DashCencBridge.parseClearKeyMap(clearKeyHex)
                    let cachedCrypto = !trackKey.isEmpty ? DashCencBridge.shared.getTrackCrypto(trackKey: trackKey) : nil
                    let ivSize = cachedCrypto?.ivSize ?? 8
                    let matchedKey: Data?
                    if let kid = cachedCrypto?.kidHex, !kid.isEmpty, let exact = keyMap.byKid[kid] {
                        matchedKey = exact
                    } else {
                        matchedKey = keyMap.fallback
                    }
                    if let keyData = matchedKey {
                        outData = DashCencBridge.decryptMediaSegment(rawData, keyData: keyData, defaultIvSize: ivSize)
                    }
                }
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "video/mp4", extraHeaders: ["Accept-Ranges": "bytes"], body: method == "HEAD" ? Data() : outData, explicitContentLength: outData.count)
                return
            }

            // 5. Direct Film4k intercept (/getlink/extra-play.m3u8?provider=film4k&slug=...)
            if let u = URL(string: targetUrl),
               BackendClient.isBackendHost(u.host),
               u.path == "/getlink/extra-play.m3u8",
               let qComps = URLComponents(url: u, resolvingAgainstBaseURL: false),
               qComps.queryItems?.first(where: { $0.name == "provider" })?.value == "film4k",
               let slug = qComps.queryItems?.first(where: { $0.name == "slug" })?.value {
                let ep = qComps.queryItems?.first(where: { $0.name == "ep" })?.value ?? "first"
                let f4kOrigin = await BackendClient.shared.currentFilm4kOrigin()
                let resolved = try await Film4kResolver.shared.resolveFilteredMasterM3u8(origin: f4kOrigin, slug: slug, ep: ep)
                let processed = processMasterQualities(manifest: resolved.manifest, sessionId: sessionId, qualityIndex: qualityIndex)
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: resolved.finalUrl,
                    referer: "\(f4kOrigin)/",
                    userAgent: Film4kResolver.browserUA,
                    origin: f4kOrigin
                )
                let body = Data(rewritten.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 6. Direct Ok.ru highlight intercept (/hl?id=...)
            if let okruId = OkruHighlightResolver.extractOkruId(from: targetUrl),
               let okHls = await OkruHighlightResolver.shared.tryResolveMasterHls(okruId: okruId) {
                let processed = processMasterQualities(manifest: okHls.manifestText, sessionId: sessionId, qualityIndex: qualityIndex)
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: okHls.finalUrl,
                    referer: "",
                    userAgent: okHls.userAgent,
                    origin: ""
                )
                let body = Data(rewritten.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 7. Streaming passthrough ONLY for /proxy/media (progressive MP4 / live radio; never double-fetches HLS segments)
            if path == "/proxy/media" && !targetUrl.lowercased().contains(".png") && !targetUrl.lowercased().contains(".image") && !targetUrl.lowercased().contains(".m3u8") {
                if try await tryStreamLargeOrLiveMedia(fd: fd, method: method, targetUrl: targetUrl, referer: referer, userAgent: ua, origin: origin, rangeHeader: rangeHeader) {
                    return
                }
            }

            // 8. Generic upstream fetch with retry + token refresh + PNG unwrapping + HLS/DASH auto-detection
            let (rawData, httpResp) = try await fetchUpstreamWithRetry(
                targetUrl: targetUrl,
                referer: referer,
                userAgent: ua,
                origin: origin,
                rangeHeader: rangeHeader
            )

            let finalUrl = httpResp.url?.absoluteString ?? targetUrl
            var contentType = httpResp.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"

            // If upstream returned a non-2xx error, forward cleanly
            guard (200..<300).contains(httpResp.statusCode) else {
                sendPacket(fd: fd, status: httpResp.statusCode, statusText: "Upstream Error", contentType: contentType, body: method == "HEAD" ? Data() : rawData, explicitContentLength: rawData.count)
                return
            }

            // Auto-upgrade unexpected MPEG-DASH XML response on /proxy/master.m3u8 to HLS v7!
            if isLikelyMpd(data: rawData, url: finalUrl, contentType: contentType),
               let finalURLObj = URL(string: finalUrl),
               let mpd = DashCencBridge.shared.parseMpd(xmlData: rawData, finalUrl: finalURLObj) {
                DashCencBridge.shared.storeMpd(mpd, for: targetUrl)
                let rawMaster = DashCencBridge.shared.buildMasterHls(
                    mpd: mpd,
                    mpdOriginalUrl: targetUrl,
                    referer: referer,
                    userAgent: ua,
                    origin: origin,
                    clearKey: clearKeyHex
                ) { repId, _ in
                    self.buildProxyURL(
                        route: "/proxy/dash-media.m3u8",
                        targetUrl: targetUrl,
                        referer: referer,
                        userAgent: ua,
                        origin: origin,
                        clearKeyHex: clearKeyHex,
                        dashRepId: repId
                    )?.absoluteString ?? ""
                }
                let processed = processMasterQualities(manifest: rawMaster, sessionId: sessionId, qualityIndex: qualityIndex)
                let body = Data(processed.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // Unwrap fake-PNG disguised segments (VSMOV / Film4k TikTok CDN)
            var unwrapped = PngUnwrapper.unwrapIfNeeded(rawData)
            if unwrapped.isEmptyPngStub && (path == "/proxy/seg.mp4" || path == "/proxy/seg.ts") {
                if let (retryData, retryResp) = try? await fetchUpstreamWithRetry(targetUrl: targetUrl, referer: referer, userAgent: ua, origin: origin, rangeHeader: rangeHeader),
                   (200..<300).contains(retryResp.statusCode) {
                    let retryUnwrapped = PngUnwrapper.unwrapIfNeeded(retryData)
                    if !retryUnwrapped.isEmptyPngStub {
                        unwrapped = retryUnwrapped
                    }
                }
            }
            var outData = unwrapped.data
            if let detectedMime = unwrapped.detectedMime {
                contentType = detectedMime
            }

            let looksLikeM3u8 = isLikelyM3u8(data: outData, url: finalUrl, contentType: contentType)
            if looksLikeM3u8, let manifestStr = String(data: outData, encoding: .utf8) {
                let processed = processMasterQualities(manifest: manifestStr, sessionId: sessionId, qualityIndex: qualityIndex)
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: finalUrl,
                    referer: referer,
                    userAgent: ua,
                    origin: origin
                )
                outData = Data(rewritten.utf8)
                contentType = "application/vnd.apple.mpegurl; charset=utf-8"
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: contentType, body: method == "HEAD" ? Data() : outData, explicitContentLength: outData.count)
                return
            }

            // Handle Range slicing cleanly when unwrapped modified byte length or upstream returned 200 for a Range request
            if let rangeHeader, let slice = sliceForRange(data: outData, rangeHeader: rangeHeader), httpResp.statusCode == 200 || unwrapped.wasUnwrapped {
                let extra = [
                    "Content-Range": "bytes \(slice.start)-\(slice.end)/\(outData.count)",
                    "Accept-Ranges": "bytes"
                ]
                sendPacket(
                    fd: fd,
                    status: 206,
                    statusText: "Partial Content",
                    contentType: contentType,
                    extraHeaders: extra,
                    body: method == "HEAD" ? Data() : slice.data,
                    explicitContentLength: slice.data.count
                )
                return
            }

            var extraHeaders: [String: String] = ["Accept-Ranges": "bytes"]
            if httpResp.statusCode == 206, let cr = httpResp.value(forHTTPHeaderField: "Content-Range"), !unwrapped.wasUnwrapped {
                extraHeaders["Content-Range"] = cr
            }
            let statusText = httpResp.statusCode == 206 ? "Partial Content" : "OK"
            sendPacket(
                fd: fd,
                status: httpResp.statusCode,
                statusText: statusText,
                contentType: contentType,
                extraHeaders: extraHeaders,
                body: method == "HEAD" ? Data() : outData,
                explicitContentLength: outData.count
            )
        } catch {
            sendPacket(fd: fd, status: 502, statusText: "Bad Gateway", contentType: "text/plain; charset=utf-8", body: Data("Upstream proxy error".utf8))
        }
    }

    // MARK: - MPD Fetch Helper

    private func fetchAndParseMpd(originalUrl: String, referer: String, userAgent: String, origin: String, allowCache: Bool) async throws -> DashCencBridge.ParsedMpd {
        if allowCache, let cached = DashCencBridge.shared.cachedMpd(for: originalUrl, maxAge: 1.1) {
            return cached
        }
        let fetchTarget = allowCache ? DashCencBridge.shared.preferredFetchUrl(for: originalUrl) : originalUrl
        do {
            let (data, resp) = try await fetchUpstreamWithRetry(targetUrl: fetchTarget, referer: referer, userAgent: userAgent, origin: origin, rangeHeader: nil)
            if (200..<300).contains(resp.statusCode),
               let finalUrl = resp.url ?? URL(string: fetchTarget),
               let parsed = DashCencBridge.shared.parseMpd(xmlData: data, finalUrl: finalUrl) {
                DashCencBridge.shared.storeMpd(parsed, for: originalUrl)
                return parsed
            }
        } catch {
            if fetchTarget == originalUrl { throw error }
        }

        // If pinned CDN token expired/failed, clear pin and re-fetch from original redirect URL
        if fetchTarget != originalUrl {
            DashCencBridge.shared.clearPinnedUrl(for: originalUrl)
            let (data, resp) = try await fetchUpstreamWithRetry(targetUrl: originalUrl, referer: referer, userAgent: userAgent, origin: origin, rangeHeader: nil)
            if (200..<300).contains(resp.statusCode),
               let finalUrl = resp.url ?? URL(string: originalUrl),
               let parsed = DashCencBridge.shared.parseMpd(xmlData: data, finalUrl: finalUrl) {
                DashCencBridge.shared.storeMpd(parsed, for: originalUrl)
                return parsed
            }
        }
        throw URLError(.cannotParseResponse)
    }

    // MARK: - Streaming Passthrough for Large / Live Non-PNG Binary Media

    private func tryStreamLargeOrLiveMedia(
        fd: Int32,
        method: String,
        targetUrl: String,
        referer: String,
        userAgent: String,
        origin: String,
        rangeHeader: String?
    ) async throws -> Bool {
        guard let url = URL(string: targetUrl), !BackendClient.isBackendHost(url.host) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = method == "HEAD" ? "HEAD" : "GET"
        req.timeoutInterval = 18
        if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if !origin.isEmpty { req.setValue(origin, forHTTPHeaderField: "Origin") }
        req.setValue(userAgent.isEmpty ? Film4kResolver.browserUA : userAgent, forHTTPHeaderField: "User-Agent")
        if let rangeHeader, !rangeHeader.isEmpty { req.setValue(rangeHeader, forHTTPHeaderField: "Range") }

        let (asyncBytes, resp) = try await session.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else { return false }
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream").lowercased()
        let contentLength = http.expectedContentLength

        // Only stream directly when it's clearly NOT a playlist, NOT XML, and NOT a disguised PNG!
        if ct.contains("mpegurl") || ct.contains("dash+xml") || ct.contains("image/png") || ct.contains("text/html") || ct.contains("text/plain") {
            return false
        }
        // Only take the streaming path for large (> 4MB) or unknown-length live streams (radio/live TS)
        let isLargeOrLive = (contentLength < 0) || (contentLength > 4 * 1024 * 1024)
        guard isLargeOrLive else { return false }

        let statusText = http.statusCode == 206 ? "Partial Content" : "OK"
        var header = "HTTP/1.1 \(http.statusCode) \(statusText)\r\n"
        header += "Content-Type: \(http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream")\r\n"
        if contentLength >= 0 {
            header += "Content-Length: \(contentLength)\r\n"
        }
        if let cr = http.value(forHTTPHeaderField: "Content-Range") {
            header += "Content-Range: \(cr)\r\n"
        }
        header += "Accept-Ranges: bytes\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"

        guard writeAll(fd: fd, data: Data(header.utf8)) else { return true }
        if method == "HEAD" { return true }

        var chunk = [UInt8]()
        chunk.reserveCapacity(32768)
        for try await byte in asyncBytes {
            chunk.append(byte)
            if chunk.count >= 32768 {
                if !writeAll(fd: fd, bytes: chunk) { return true }
                chunk.removeAll(keepingCapacity: true)
            }
        }
        if !chunk.isEmpty {
            _ = writeAll(fd: fd, bytes: chunk)
        }
        return true
    }

    // MARK: - Upstream Fetch with Retry, Token Refresh & Primary/Standby Failover

    private func fetchUpstreamWithRetry(
        targetUrl: String,
        referer: String,
        userAgent: String,
        origin: String,
        rangeHeader: String?
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: targetUrl) else { throw URLError(.badURL) }
        var attemptUrl = url

        if BackendClient.isBackendHost(url.host) {
            let active = await BackendClient.shared.currentActiveHost()
            let pq = url.path + (url.query.map { "?\($0)" } ?? "")
            if let switched = URL(string: "https://\(active)\(pq)") {
                attemptUrl = switched
            }
        }

        var lastErr: Error?
        var refreshedTokenOnce = false

        for attempt in 0..<2 {
            var req = URLRequest(url: attemptUrl)
            req.httpMethod = "GET"
            req.timeoutInterval = attempt == 0 ? 15 : 22
            if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
            if !origin.isEmpty { req.setValue(origin, forHTTPHeaderField: "Origin") }
            req.setValue(userAgent.isEmpty ? Film4kResolver.browserUA : userAgent, forHTTPHeaderField: "User-Agent")
            if let rangeHeader, !rangeHeader.isEmpty {
                req.setValue(rangeHeader, forHTTPHeaderField: "Range")
            }
            let isBackend = BackendClient.isBackendHost(attemptUrl.host)
            if isBackend {
                req.setValue(KeychainStore.shared.getOrCreateDeviceId(), forHTTPHeaderField: "X-Device")
                let tok = await BackendClient.shared.currentToken()
                if !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-Access-Token") }
            }

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if (200..<300).contains(http.statusCode) {
                    return (data, http)
                }
                if isBackend && (http.statusCode == 401 || http.statusCode == 403) && !refreshedTokenOnce {
                    refreshedTokenOnce = true
                    if await BackendClient.shared.forceRefreshToken() != nil {
                        continue
                    }
                }
                if attempt == 0 && (http.statusCode >= 500 || http.statusCode == 429) {
                    if isBackend {
                        let alt = (attemptUrl.host?.lowercased() == BackendClient.primaryHost) ? BackendClient.standbyHost : BackendClient.primaryHost
                        let pq = attemptUrl.path + (attemptUrl.query.map { "?\($0)" } ?? "")
                        if let altUrl = URL(string: "https://\(alt)\(pq)") { attemptUrl = altUrl }
                    }
                    continue
                }
                return (data, http)
            } catch {
                lastErr = error
                if attempt == 0 && isBackend {
                    let alt = (attemptUrl.host?.lowercased() == BackendClient.primaryHost) ? BackendClient.standbyHost : BackendClient.primaryHost
                    let pq = attemptUrl.path + (attemptUrl.query.map { "?\($0)" } ?? "")
                    if let altUrl = URL(string: "https://\(alt)\(pq)") { attemptUrl = altUrl }
                }
            }
        }
        throw lastErr ?? URLError(.cannotLoadFromNetwork)
    }

    // MARK: - Master HLS Quality Parsing & Variant Filtering

    private func processMasterQualities(manifest: String, sessionId: String?, qualityIndex: Int?) -> String {
        guard manifest.contains("#EXT-X-STREAM-INF:") else { return manifest }
        if let sid = sessionId, !sid.isEmpty {
            let parsed = parseMasterVariants(from: manifest)
            if parsed.count > 1 {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: Self.qualitiesDetectedNotification,
                        object: nil,
                        userInfo: ["sid": sid, "qualities": parsed]
                    )
                }
            }
        }
        if let qi = qualityIndex, qi >= 0 {
            return filterMasterPlaylist(manifest, keepVariantIndex: qi)
        }
        return manifest
    }

    public func parseMasterVariants(from manifest: String) -> [StreamQualityOption] {
        let lines = manifest.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

        var rawVariants: [StreamQualityOption] = []
        var variantIdx = 0
        for line in lines {
            if line.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                var w = 0
                var h = 0
                if let resRange = line.range(of: #"RESOLUTION=(\d+)x(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
                    let digits = String(line[resRange]).replacingOccurrences(of: "RESOLUTION=", with: "", options: .caseInsensitive)
                    let parts = digits.split(separator: "x")
                    if parts.count == 2 {
                        w = Int(parts[0]) ?? 0
                        h = Int(parts[1]) ?? 0
                    }
                }
                var bw = 0
                if let bwRange = line.range(of: #"(?:^|,)BANDWIDTH=(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
                    let bwStr = String(line[bwRange]).replacingOccurrences(of: ",", with: "")
                        .replacingOccurrences(of: "BANDWIDTH=", with: "", options: .caseInsensitive)
                    bw = Int(bwStr) ?? 0
                }
                let minDim = (w > 0 && h > 0) ? min(w, h) : max(w, h)
                let (label, shortLabel) = Self.formatQualityLabels(minDim: minDim, bandwidth: bw, index: variantIdx)
                rawVariants.append(StreamQualityOption(
                    id: "v:\(variantIdx)",
                    label: label,
                    shortLabel: shortLabel,
                    minDimension: minDim,
                    bandwidth: bw,
                    variantIndex: variantIdx
                ))
                variantIdx += 1
            }
        }

        guard !rawVariants.isEmpty else { return [.auto] }

        var bestByShort: [String: StreamQualityOption] = [:]
        for opt in rawVariants {
            if let cur = bestByShort[opt.shortLabel] {
                if opt.bandwidth > cur.bandwidth { bestByShort[opt.shortLabel] = opt }
            } else {
                bestByShort[opt.shortLabel] = opt
            }
        }
        let sorted = bestByShort.values.sorted { lhs, rhs in
            if lhs.minDimension != rhs.minDimension { return lhs.minDimension > rhs.minDimension }
            return lhs.bandwidth > rhs.bandwidth
        }
        return [.auto] + sorted
    }

    private static func formatQualityLabels(minDim: Int, bandwidth: Int, index: Int) -> (String, String) {
        if minDim >= 2100 { return ("4K (2160p)", "4K") }
        if minDim >= 1400 { return ("2K (1440p)", "2K") }
        if minDim >= 1000 { return ("1080p Full HD", "1080p") }
        if minDim >= 700 { return ("720p HD", "720p") }
        if minDim >= 450 { return ("480p SD", "480p") }
        if minDim >= 320 { return ("360p", "360p") }
        if minDim >= 200 { return ("240p", "240p") }
        if minDim > 0 { return ("\(minDim)p", "\(minDim)p") }
        if bandwidth > 0 {
            let kbps = max(1, bandwidth / 1000)
            return ("\(kbps) kbps", "\(kbps)k")
        }
        return ("Chất lượng #\(index + 1)", "Q\(index + 1)")
    }

    private func filterMasterPlaylist(_ manifest: String, keepVariantIndex: Int) -> String {
        let lines = manifest.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }

        var out: [String] = []
        var variantIdx = 0
        var keptAny = false
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                let keep = (variantIdx == keepVariantIndex)
                if keep {
                    out.append(lines[i])
                    keptAny = true
                }
                var j = i + 1
                while j < lines.count {
                    let nextTrim = lines[j].trimmingCharacters(in: .whitespacesAndNewlines)
                    if nextTrim.isEmpty { j += 1; continue }
                    if !nextTrim.hasPrefix("#") {
                        if keep { out.append(lines[j]) }
                        i = j
                        break
                    } else {
                        if keep { out.append(lines[j]) }
                    }
                    j += 1
                }
                variantIdx += 1
            } else {
                out.append(lines[i])
            }
            i += 1
        }
        return keptAny ? (out.joined(separator: "\n") + "\n") : manifest
    }

    // MARK: - HLS Rewriter

    public func rewriteHlsPlaylist(_ text: String, baseUrl: String, referer: String, userAgent: String, origin: String) -> String {
        guard let base = URL(string: baseUrl) else { return text }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        var out: [String] = []
        out.reserveCapacity(lines.count)
        var expectingStreamInfUri = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if !trimmed.hasPrefix("#") {
                let forceChildPlaylist = expectingStreamInfUri
                expectingStreamInfUri = false
                if let resolved = URL(string: trimmed, relativeTo: base)?.absoluteString {
                    let low = resolved.lowercased()
                    // Critical for AVPlayer (especially Ok.ru /vkuser.net highlights whose variant URI ends with "/video/"):
                    // ANY URI immediately following #EXT-X-STREAM-INF MUST use a .m3u8 path extension!
                    let isChildPlaylist = forceChildPlaylist
                        || low.contains(".m3u8")
                        || trimmed.lowercased().contains(".m3u8")
                        || low.contains("/getlink/")
                    let route: String
                    if isChildPlaylist { route = "/proxy/playlist.m3u8" }
                    else if low.contains(".vtt") { route = "/proxy/sub.vtt" }
                    else if low.contains(".mp4") || low.contains(".m4s") { route = "/proxy/seg.mp4" }
                    else { route = "/proxy/seg.ts" }
                    if let proxied = buildProxyURL(route: route, targetUrl: resolved, referer: referer, userAgent: userAgent, origin: origin) {
                        out.append(proxied.absoluteString)
                        continue
                    }
                }
                out.append(trimmed)
                continue
            }

            var line = trimmed
            let upperLine = line.uppercased()
            if upperLine.hasPrefix("#EXT-X-STREAM-INF:") {
                expectingStreamInfUri = true
            } else if upperLine.hasPrefix("#EXT-X-MEDIA:") {
                line = Film4kResolver.cleanBrandFromMediaName(line)
            }

            if line.contains("URI=\"") {
                line = rewriteUriAttr(in: line, base: base, referer: referer, userAgent: userAgent, origin: origin)
            }
            out.append(line)
        }
        return out.joined(separator: "\n") + "\n"
    }

    private func rewriteUriAttr(in line: String, base: URL, referer: String, userAgent: String, origin: String) -> String {
        let pattern = #"URI="([^"]+)""#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return line }
        let ns = line as NSString
        let matches = re.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return line }

        let upper = line.uppercased()
        let isMediaTag = upper.hasPrefix("#EXT-X-MEDIA:") || upper.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:")
        let isMapTag = upper.hasPrefix("#EXT-X-MAP:")
        let isKeyTag = upper.hasPrefix("#EXT-X-KEY:")
        var result = line
        for m in matches.reversed() {
            let rawUri = ns.substring(with: m.range(at: 1))
            if rawUri.lowercased().hasPrefix("data:") { continue }
            guard let resolved = URL(string: rawUri, relativeTo: base)?.absoluteString else { continue }
            let route: String
            if isMediaTag || resolved.lowercased().contains(".m3u8") { route = "/proxy/playlist.m3u8" }
            else if isMapTag { route = "/proxy/seg.mp4" }
            else if isKeyTag { route = "/proxy/key.bin" }
            else { route = "/proxy/media" }
            if let proxied = buildProxyURL(route: route, targetUrl: resolved, referer: referer, userAgent: userAgent, origin: origin),
               let r = Range(m.range(at: 0), in: result) {
                result.replaceSubrange(r, with: "URI=\"\(proxied.absoluteString)\"")
            }
        }
        return result
    }

    // MARK: - Sniffing & Range Slicing

    private func isLikelyM3u8(data: Data, url: String, contentType: String) -> Bool {
        if data.count > 4 * 1024 * 1024 { return false }
        let head = String(data: data.prefix(64), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if head.hasPrefix("#EXTM3U") { return true }
        let ct = contentType.lowercased()
        if ct.contains("mpegurl") && head.contains("#EXT") { return true }
        if url.lowercased().contains(".m3u8") && head.contains("#EXT") { return true }
        return false
    }

    private func isLikelyMpd(data: Data, url: String, contentType: String) -> Bool {
        if data.count > 4 * 1024 * 1024 { return false }
        let head = String(data: data.prefix(256), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if head.contains("<MPD") { return true }
        let ct = contentType.lowercased()
        if ct.contains("dash+xml") && head.hasPrefix("<") { return true }
        if url.lowercased().contains(".mpd") && head.contains("<MPD") { return true }
        return false
    }

    private func sliceForRange(data: Data, rangeHeader: String) -> (start: Int, end: Int, data: Data)? {
        guard !data.isEmpty else { return nil }
        let lower = rangeHeader.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.hasPrefix("bytes=") else { return nil }
        let spec = String(lower.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let total = data.count
        var start = Int(parts[0]) ?? 0
        var end = parts[1].isEmpty ? (total - 1) : (Int(parts[1]) ?? (total - 1))
        if start < 0 { start = 0 }
        if end >= total { end = total - 1 }
        guard start <= end else { return nil }
        return (start, end, data.subdata(in: start..<(end + 1)))
    }

    // MARK: - Query Parsing & Base64URL

    private struct ParsedProxyRequest {
        let path: String
        let targetUrl: String
        let referer: String
        let userAgent: String
        let origin: String
        let clearKeyHex: String
        let dashRepId: String
        let trackKey: String
        let sessionId: String?
        let qualityIndex: Int?
    }

    private func parseProxyQuery(rawTarget: String) -> ParsedProxyRequest? {
        let path: String
        let query: String
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            query = String(rawTarget[rawTarget.index(after: qIdx)...])
        } else {
            path = rawTarget
            query = ""
        }
        guard path.hasPrefix("/proxy") else { return nil }

        var params: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            params[String(kv[0])] = String(kv[1])
        }

        let targetUrl: String
        if let uB64 = params["u"], let decoded = Self.b64uDecode(uB64), !decoded.isEmpty {
            targetUrl = decoded
        } else if let rawU = params["url"]?.removingPercentEncoding, !rawU.isEmpty {
            targetUrl = rawU
        } else {
            return nil
        }

        let ref = params["r"].flatMap(Self.b64uDecode) ?? params["ref"]?.removingPercentEncoding ?? ""
        let ua = params["a"].flatMap(Self.b64uDecode) ?? params["ua"]?.removingPercentEncoding ?? ""
        let ori = params["o"].flatMap(Self.b64uDecode) ?? params["ori"]?.removingPercentEncoding ?? ""
        let ck = params["k"].flatMap(Self.b64uDecode) ?? ""
        let rep = params["rep"].flatMap(Self.b64uDecode) ?? ""
        let tk = params["tk"].flatMap(Self.b64uDecode) ?? ""
        let sid = params["sid"]
        let qi = params["qi"].flatMap { Int($0) }

        return ParsedProxyRequest(
            path: path,
            targetUrl: targetUrl,
            referer: ref,
            userAgent: ua,
            origin: ori,
            clearKeyHex: ck,
            dashRepId: rep,
            trackKey: tk,
            sessionId: sid,
            qualityIndex: qi
        )
    }

    public static func b64uEncode(_ str: String) -> String {
        Data(str.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func b64uDecode(_ str: String) -> String? {
        var s = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 { s += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Low-Level POSIX Socket I/O (offloaded from Swift cooperative pool)

    private func readHttpHeadersAsync(fd: Int32) async -> String? {
        await withCheckedContinuation { cont in
            ioQueue.async {
                cont.resume(returning: self.readHttpHeadersSync(fd: fd))
            }
        }
    }

    private func readHttpHeadersSync(fd: Int32) -> String? {
        var acc = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let marker = Data([0x0D, 0x0A, 0x0D, 0x0A])

        while acc.count < 65536 {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            acc.append(contentsOf: buf[0..<n])
            if let range = acc.range(of: marker) {
                return String(data: acc.subdata(in: 0..<range.lowerBound), encoding: .utf8)
            }
        }
        return nil
    }

    private func sendPacket(
        fd: Int32,
        status: Int,
        statusText: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data,
        explicitContentLength: Int? = nil
    ) {
        let len = explicitContentLength ?? body.count
        var header = "HTTP/1.1 \(status) \(statusText)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(len)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"

        _ = writeAll(fd: fd, data: Data(header.utf8))
        if !body.isEmpty {
            _ = writeAll(fd: fd, data: body)
        }
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            let total = rawBuf.count
            while sent < total {
                let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }

    private func writeAll(fd: Int32, bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBufferPointer { buf -> Bool in
            guard let base = buf.baseAddress else { return true }
            var sent = 0
            let total = buf.count
            while sent < total {
                let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }

    // MARK: - Redirect Delegate (strips backend auth headers when redirecting to external CDNs)

    private final class RedirectHeaderDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            var next = request
            if let orig = task.originalRequest {
                if let ua = orig.value(forHTTPHeaderField: "User-Agent") {
                    next.setValue(ua, forHTTPHeaderField: "User-Agent")
                }
                if let ref = orig.value(forHTTPHeaderField: "Referer") {
                    next.setValue(ref, forHTTPHeaderField: "Referer")
                }
                if let ori = orig.value(forHTTPHeaderField: "Origin") {
                    next.setValue(ori, forHTTPHeaderField: "Origin")
                }
            }
            // Never leak X-Device / X-Access-Token to external third-party streaming CDNs!
            if !BackendClient.isBackendHost(next.url?.host) {
                next.setValue(nil, forHTTPHeaderField: "X-Device")
                next.setValue(nil, forHTTPHeaderField: "X-Access-Token")
            }
            completionHandler(next)
        }
    }
}

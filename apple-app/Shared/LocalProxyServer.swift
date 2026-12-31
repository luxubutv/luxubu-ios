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
    public static let subtitlesDetectedNotification = Notification.Name("app.luxubu.localproxy.subtitlesDetected")

    private let acceptQueue = DispatchQueue(label: "app.luxubu.localproxy.accept", qos: .userInitiated)
    private let airplayAcceptQueue = DispatchQueue(label: "app.luxubu.localproxy.airplayAccept", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "app.luxubu.localproxy.io", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()
    private var serverFd: Int32 = -1
    private var boundPort: UInt16 = 0
    private var isAccepting: Bool = false
    private var airplayServerFd: Int32 = -1
    private var airplayBoundPort: UInt16 = 0
    private var isAirPlayAccepting: Bool = false
    private var airplayLanIp: String = ""
    private var ytBundles: [String: YoutubeAdaptiveBundle] = [:]
    private var ytBundleOrder: [String] = []
    private var ytSidxCache: [String: [(offset: Int64, size: Int64, duration: Double)]] = [:]

    private let redirectDelegate = RedirectHeaderDelegate()
    private let session: URLSession

    private static let uriAttrRe = try! NSRegularExpression(pattern: #"URI="([^"]+)""#)
    private static let resAttrRe = try! NSRegularExpression(pattern: #"RESOLUTION=(\d+)x(\d+)"#, options: .caseInsensitive)
    private static let bwAttrRe = try! NSRegularExpression(pattern: #"(?:^|,)BANDWIDTH=(\d+)"#, options: .caseInsensitive)

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 180
        cfg.httpMaximumConnectionsPerHost = 12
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
            var rcvTv = timeval(tv_sec: 20, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &rcvTv, socklen_t(MemoryLayout<timeval>.size))
            var sndTv = timeval(tv_sec: 60, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &sndTv, socklen_t(MemoryLayout<timeval>.size))

            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.handleClientSocket(fd: clientFd, isAirPlayLan: false)
            }
        }
    }

    // MARK: - On-Demand Wi-Fi LAN AirPlay Bridge (Active ONLY While Casting to AirPlay 2 TV / Apple TV)

    /// Returns the device's active Wi-Fi IPv4 address (e.g. en0 = 192.168.x.x) for AirPlay 2 receiver reachability.
    public func activeWifiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>? = nil
        guard Darwin.getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { Darwin.freeifaddrs(ifaddr) }

        var fallbackPrivate: String? = nil
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && isRunning && !isLoopback,
               let addr = cur.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    let ifName = cur.pointee.ifa_name.map { String(cString: $0) } ?? ""
                    if !ip.isEmpty && !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
                        if ifName == "en0" {
                            return ip
                        }
                        if ifName.hasPrefix("en") && fallbackPrivate == nil {
                            fallbackPrivate = ip
                        }
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return fallbackPrivate
    }

    private static func isPrivateOrLoopbackIPv4(_ ipHostOrder: UInt32) -> Bool {
        let a = (ipHostOrder >> 24) & 0xFF
        let b = (ipHostOrder >> 16) & 0xFF
        if a == 127 { return true }
        if a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 169 && b == 254 { return true } // peer-to-peer / AWDL link-local AirPlay
        return false
    }

    /// Lazily starts a LAN-reachable HTTP/1.1 listener on 0.0.0.0:<ephemeralPort> ONLY when AirPlay is active.
    public func ensureAirPlayLanRunning() -> (host: String, port: UInt16)? {
        guard let wifiIp = activeWifiIPv4() else { return nil }
        stateLock.lock()
        if airplayServerFd >= 0 && airplayBoundPort > 0 && isAirPlayAccepting {
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let ok = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.getsockname(airplayServerFd, saPtr, &len) == 0
                }
            }
            if ok {
                self.airplayLanIp = wifiIp
                let p = self.airplayBoundPort
                stateLock.unlock()
                return (wifiIp, p)
            }
            Darwin.close(airplayServerFd)
            airplayServerFd = -1
            airplayBoundPort = 0
            isAirPlayAccepting = false
        }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            stateLock.unlock()
            return nil
        }

        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = 0
        sin.sin_addr = in_addr(s_addr: UInt32(INADDR_ANY).bigEndian)

        let bindOk = withUnsafePointer(to: &sin) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOk == 0, Darwin.listen(fd, 128) == 0 else {
            Darwin.close(fd)
            stateLock.unlock()
            return nil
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
            return nil
        }

        let assignedPort = UInt16(bigEndian: boundAddr.sin_port)
        self.airplayServerFd = fd
        self.airplayBoundPort = assignedPort
        self.airplayLanIp = wifiIp
        self.isAirPlayAccepting = true
        stateLock.unlock()

        airplayAcceptQueue.async { [weak self] in
            self?.runAirPlayAcceptLoop(listenFd: fd)
        }
        return (wifiIp, assignedPort)
    }

    public func stopAirPlayLan() {
        stateLock.lock()
        let fd = airplayServerFd
        airplayServerFd = -1
        airplayBoundPort = 0
        isAirPlayAccepting = false
        airplayLanIp = ""
        stateLock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private func runAirPlayAcceptLoop(listenFd: Int32) {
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
                if self.airplayServerFd == listenFd {
                    Darwin.close(listenFd)
                    self.airplayServerFd = -1
                    self.airplayBoundPort = 0
                    self.isAirPlayAccepting = false
                }
                stateLock.unlock()
                return
            }

            // Security guard: accept AirPlay LAN requests ONLY from private Wi-Fi LAN / link-local / loopback peers
            let peerIpHost = UInt32(bigEndian: clientAddr.sin_addr.s_addr)
            guard Self.isPrivateOrLoopbackIPv4(peerIpHost) else {
                Darwin.close(clientFd)
                continue
            }

            var yes: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var rcvTv = timeval(tv_sec: 20, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &rcvTv, socklen_t(MemoryLayout<timeval>.size))
            var sndTv = timeval(tv_sec: 60, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &sndTv, socklen_t(MemoryLayout<timeval>.size))

            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.handleClientSocket(fd: clientFd, isAirPlayLan: true)
            }
        }
    }

    public enum AirPlayRouteResult: Sendable {
        case directHttps(URL)
        case lanBridge(URL)
        case needsWifi
    }

    /// Resolves an AirPlay-receiver-reachable playback URL (NEVER 127.0.0.1!):
    ///  - Tier 1: Direct public HTTPS URL when stream needs no proxy/unwrapping/custom Referer (Cinemas 1,2,4,5,6,8, public Live TV/Sports/MP4/Ok.ru)
    ///  - Tier 2: Wi-Fi LAN AirPlay Bridge (`http://<en0-ip>:<airplayPort>/proxy/...`) for Film4K Cinema 7 (fake-PNG), Cinema 3 VSMOV, DASH ClearKey Live TV, and custom-Referer streams.
    public func prepareAirPlayPlayableURL(
        rawUrl: String,
        resolvedUrl: String,
        referer: String = "",
        userAgent: String = "",
        origin: String = "",
        manifestType: String = "",
        clearKeyHex: String = "",
        isDash: Bool = false,
        sessionId: String? = nil,
        qualityIndex: Int? = nil,
        targetHeight: Int? = nil,
        nonce: Int? = nil
    ) async -> AirPlayRouteResult {
        let target = resolvedUrl.isEmpty ? rawUrl : resolvedUrl
        let lower = target.lowercased()
        let hasCustomHeaders = !referer.isEmpty || !origin.isEmpty || !userAgent.isEmpty
        let isFilm4k = lower.contains("provider=film4k") || lower.contains("film4k")
        let isVsmov = lower.contains("/getlink/vsmov-play") || lower.contains("streamvsmov")
        let isDashLike = isDash
            || !clearKeyHex.isEmpty
            || manifestType.lowercased() == "mpd"
            || manifestType.lowercased() == "dash"
            || lower.contains(".mpd")
            || lower.contains("/mpd.php")
            || lower.contains("dash_drm")

        // Tier 1a: Direct progressive MP4/MOV/Audio with no custom headers
        let pathNoQuery = URL(string: target)?.path.lowercased() ?? lower
        let isDirectMediaExt = pathNoQuery.hasSuffix(".mp4")
            || pathNoQuery.hasSuffix(".m4v")
            || pathNoQuery.hasSuffix(".mov")
            || pathNoQuery.hasSuffix(".mp3")
            || pathNoQuery.hasSuffix(".aac")
            || pathNoQuery.hasSuffix(".m4a")
        if isDirectMediaExt && !hasCustomHeaders && !BackendClient.isBackendHost(URL(string: target)?.host) {
            if let direct = URL(string: target), direct.scheme?.lowercased() == "https" {
                return .directHttps(direct)
            }
        }

        // Tier 1b: Direct public HTTPS HLS streams without fake-PNG / DASH / Referer / VSMOV / Film4K
        if !isDashLike && !isFilm4k && !isVsmov && !hasCustomHeaders {
            // Resolve Ok.ru highlight to its direct public HLS master URL if available
            if let okId = OkruHighlightResolver.extractOkruId(from: target),
               let okHls = await OkruHighlightResolver.shared.tryResolveMasterHls(okruId: okId),
               let u = URL(string: okHls.finalUrl),
               u.scheme?.lowercased() == "https",
               !okHls.manifestText.lowercased().contains(".png") {
                return .directHttps(u)
            }

            // Resolve Worker 302 redirect (e.g. /getlink/extra-play.m3u8 for HiHi/NP/CoBe or /getlink/sport-play.m3u8)
            // to its public CDN HTTPS .m3u8 URL whenever it needs no PNG unwrapping!
            if let u = URL(string: target), BackendClient.isBackendHost(u.host) {
                if let (data, resp) = try? await fetchUpstreamWithRetry(
                    targetUrl: target,
                    referer: "",
                    userAgent: "",
                    origin: "",
                    rangeHeader: nil
                ), (200..<300).contains(resp.statusCode),
                   let finalU = resp.url,
                   finalU.scheme?.lowercased() == "https",
                   !BackendClient.isBackendHost(finalU.host) {
                    let bodyText = String(data: data, encoding: .utf8) ?? ""
                    let looksCleanHls = bodyText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U")
                        && !bodyText.lowercased().contains(".png")
                        && !bodyText.lowercased().contains(".jpg")
                    if looksCleanHls {
                        return .directHttps(finalU)
                    }
                }
            } else if let u = URL(string: target),
                      u.scheme?.lowercased() == "https",
                      (lower.contains(".m3u8") || !isDashLike) {
                // Quick sanity check that public HTTPS HLS does not disguise segments as PNG
                if let (data, resp) = try? await fetchUpstreamWithRetry(
                    targetUrl: target,
                    referer: "",
                    userAgent: "",
                    origin: "",
                    rangeHeader: nil
                ), (200..<300).contains(resp.statusCode) {
                    let finalU = resp.url ?? u
                    let bodyText = String(data: data, encoding: .utf8) ?? ""
                    if bodyText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U"),
                       !bodyText.lowercased().contains(".png") {
                        return .directHttps(finalU)
                    }
                }
            }
        }

        // Tier 2: Wi-Fi LAN AirPlay Bridge (Cinema 7 4K fake-PNG, Cinema 3 VSMOV, DASH ClearKey Live TV, Referer streams)
        guard let lan = ensureAirPlayLanRunning() else {
            return .needsWifi
        }
        let lanOrigin = "http://\(lan.host):\(lan.port)"
        let route = isDashLike ? "/proxy/dash-master.m3u8" : "/proxy/master.m3u8"
        guard let lanUrl = buildProxyURL(
            route: route,
            targetUrl: target,
            referer: referer,
            userAgent: userAgent,
            origin: origin,
            clearKeyHex: clearKeyHex,
            isPlaylistHint: true,
            sessionId: sessionId,
            qualityIndex: qualityIndex,
            targetHeight: targetHeight,
            nonce: nonce,
            proxyOrigin: lanOrigin
        ) else {
            return .needsWifi
        }
        return .lanBridge(lanUrl)
    }

    // MARK: - Smart Playable URL Builder & Preflight

    public struct PreparedPlayback: Sendable {
        public let url: URL
        public let resolvedTargetUrl: String
        public let isDash: Bool
        public let isPlaylistHint: Bool
    }

    /// Resolves the optimal playback URL for AVPlayer:
    /// - DASH / ClearKey (.mpd) -> /proxy/dash-master.m3u8
    /// - Known HLS / backend movie/sport endpoints -> /proxy/master.m3u8
    /// - Direct MP4/AAC/MP3 with no custom headers (e.g., Sports Full Match) -> plays directly via HTTPS
    /// - Ambiguous Tivi/Sport URLs -> fast header probe to choose DASH vs HLS vs audio
    public func preparePlayableURL(
        rawUrl: String,
        referer: String = "",
        userAgent: String = "",
        origin: String = "",
        manifestType: String = "",
        clearKeyHex: String = "",
        sessionId: String? = nil,
        qualityIndex: Int? = nil,
        targetHeight: Int? = nil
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
                qualityIndex: qualityIndex,
                targetHeight: targetHeight
            ) else { return nil }
            return PreparedPlayback(url: u, resolvedTargetUrl: rawUrl, isDash: true, isPlaylistHint: true)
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
                qualityIndex: qualityIndex,
                targetHeight: targetHeight
            ) else { return nil }
            return PreparedPlayback(url: u, resolvedTargetUrl: rawUrl, isDash: false, isPlaylistHint: true)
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
                return PreparedPlayback(url: direct, resolvedTargetUrl: rawUrl, isDash: false, isPlaylistHint: false)
            }
        }

        // Ambiguous Tivi/Sport URLs (e.g. vmttv.dpdns.org/tv360/?id=..., luxubutv.pages.dev/play/...)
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
                    qualityIndex: qualityIndex,
                    targetHeight: targetHeight
                ) {
                    return PreparedPlayback(url: u, resolvedTargetUrl: probed.finalUrl, isDash: true, isPlaylistHint: true)
                }
            } else if probed.kind == .hls {
                if let u = buildProxyURL(
                    route: "/proxy/master.m3u8",
                    targetUrl: probed.finalUrl,
                    referer: referer,
                    userAgent: userAgent,
                    origin: origin,
                    sessionId: sessionId,
                    qualityIndex: qualityIndex,
                    targetHeight: targetHeight
                ) {
                    return PreparedPlayback(url: u, resolvedTargetUrl: probed.finalUrl, isDash: false, isPlaylistHint: true)
                }
            } else if probed.kind == .audioOrMp4 {
                if !hasCustomHeaders, let direct = URL(string: probed.finalUrl) {
                    return PreparedPlayback(url: direct, resolvedTargetUrl: probed.finalUrl, isDash: false, isPlaylistHint: false)
                }
                if let u = buildProxyURL(
                    route: "/proxy/media",
                    targetUrl: probed.finalUrl,
                    referer: referer,
                    userAgent: userAgent,
                    origin: origin
                ) {
                    return PreparedPlayback(url: u, resolvedTargetUrl: probed.finalUrl, isDash: false, isPlaylistHint: false)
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
            qualityIndex: qualityIndex,
            targetHeight: targetHeight
        ) else { return nil }
        return PreparedPlayback(url: u, resolvedTargetUrl: rawUrl, isDash: false, isPlaylistHint: true)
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
            let devId = KeychainStore.shared.getOrCreateDeviceId()
            req.setValue(devId, forHTTPHeaderField: "X-Device")
            let tok = await BackendClient.shared.currentToken()
            if !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-Access-Token") }
            AppProofSigner.shared.sign(request: &req, deviceId: devId)
        }
        do {
            let (asyncBytes, resp) = try await session.bytes(for: req)
            if BackendClient.isBackendHost(url.host) {
                AppProofSigner.shared.syncFromResponse(resp)
            }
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
        qualityIndex: Int? = nil,
        targetHeight: Int? = nil,
        nonce: Int? = nil,
        proxyOrigin: String? = nil
    ) -> URL? {
        let baseOrigin: String
        if let customOrigin = proxyOrigin, !customOrigin.isEmpty {
            baseOrigin = customOrigin
        } else {
            ensureRunning()
            let p = self.port
            guard p > 0 else { return URL(string: targetUrl) }
            baseOrigin = "http://127.0.0.1:\(p)"
        }

        let pathExt: String
        if let r = route {
            pathExt = r
        } else if isPlaylistHint || targetUrl.lowercased().contains(".m3u8") {
            pathExt = "/proxy/master.m3u8"
        } else {
            let low = targetUrl.lowercased()
            if low.contains(".vtt") || low.contains(".srt") || low.contains("format=vtt") || low.contains("format=srt") { pathExt = "/proxy/sub.vtt" }
            else if low.contains(".m4s") { pathExt = "/proxy/seg.m4s" }
            else if low.contains(".mp4") { pathExt = "/proxy/seg.mp4" }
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
        if let qh = targetHeight, qh > 0 { qParts.append("qh=\(qh)") }
        if let rn = nonce, rn > 0 { qParts.append("rn=\(rn)") }

        return URL(string: "\(baseOrigin)\(pathExt)?\(qParts.joined(separator: "&"))")
    }

    // MARK: - YouTube Adaptive fMP4 -> HLS v7 BYTERANGE Registry

    public func registerYoutubeAdaptive(_ bundle: YoutubeAdaptiveBundle) -> String {
        let key = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        stateLock.lock()
        ytBundles[key] = bundle
        ytBundleOrder.append(key)
        while ytBundleOrder.count > 8 {
            let evicted = ytBundleOrder.removeFirst()
            ytBundles.removeValue(forKey: evicted)
            let prefix = "\(evicted):"
            for k in Array(ytSidxCache.keys) where k.hasPrefix(prefix) {
                ytSidxCache.removeValue(forKey: k)
            }
        }
        stateLock.unlock()
        return key
    }

    private func getYoutubeBundle(_ key: String) -> YoutubeAdaptiveBundle? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ytBundles[key]
    }

    public func buildYoutubeAdaptiveURL(
        bundleKey: String,
        sessionId: String? = nil,
        qualityIndex: Int? = nil,
        targetHeight: Int? = nil,
        nonce: Int? = nil
    ) -> URL? {
        ensureRunning()
        let p = self.port
        guard p > 0 else { return nil }
        var qParts: [String] = ["ytk=\(bundleKey)"]
        if let sid = sessionId, !sid.isEmpty { qParts.append("sid=\(sid)") }
        if let qi = qualityIndex, qi >= 0 { qParts.append("qi=\(qi)") }
        if let qh = targetHeight, qh > 0 { qParts.append("qh=\(qh)") }
        if let rn = nonce, rn > 0 { qParts.append("rn=\(rn)") }
        return URL(string: "http://127.0.0.1:\(p)/proxy/yt-master.m3u8?\(qParts.joined(separator: "&"))")
    }

    // MARK: - Client Socket Handling

    private func handleClientSocket(fd: Int32, isAirPlayLan: Bool = false) async {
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

        // Compute the proxyOrigin so LAN AirPlay playlists ALWAYS emit http://<wifi-ip>:<airplayPort> (NEVER 127.0.0.1!)
        let proxyOrigin: String?
        if isAirPlayLan {
            if let hostHdr = reqHeaders["host"]?.trimmingCharacters(in: .whitespacesAndNewlines), !hostHdr.isEmpty {
                proxyOrigin = "http://\(hostHdr)"
            } else {
                stateLock.lock()
                let ip = airplayLanIp
                let apPort = airplayBoundPort
                stateLock.unlock()
                proxyOrigin = (!ip.isEmpty && apPort > 0) ? "http://\(ip):\(apPort)" : nil
            }
        } else {
            proxyOrigin = nil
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
        let targetHeight = parsedReq.targetHeight
        let ytKey = parsedReq.ytKey
        let ytItag = parsedReq.ytItag
        let rangeHeader = reqHeaders["range"]

        do {
            // 0a. YouTube Adaptive fMP4 Master Playlist -> HLS v7 Master Playlist (Apple TV 1080p/720p/480p/360p)
            if path == "/proxy/yt-master.m3u8" {
                guard let bundle = getYoutubeBundle(ytKey) else {
                    sendPacket(fd: fd, status: 404, statusText: "Not Found", contentType: "text/plain", body: Data("YT bundle expired".utf8))
                    return
                }
                let ytBase = proxyOrigin ?? "http://127.0.0.1:\(self.port)"
                let audioMediaUrl = "\(ytBase)/proxy/yt-media.m3u8?ytk=\(ytKey)&itag=\(bundle.audioTrack.itag)"
                var lines: [String] = [
                    "#EXTM3U",
                    "#EXT-X-VERSION:7",
                    "#EXT-X-INDEPENDENT-SEGMENTS",
                    "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"yt-audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(audioMediaUrl)\""
                ]
                for v in bundle.videoTracks {
                    let videoMediaUrl = "\(ytBase)/proxy/yt-media.m3u8?ytk=\(ytKey)&itag=\(v.itag)"
                    let bw = max(1, v.bandwidth + bundle.audioTrack.bandwidth)
                    let resAttr = (v.width > 0 && v.height > 0) ? ",RESOLUTION=\(v.width)x\(v.height)" : ""
                    let codecsAttr: String
                    if !v.codecs.isEmpty && !bundle.audioTrack.codecs.isEmpty {
                        codecsAttr = ",CODECS=\"\(v.codecs),\(bundle.audioTrack.codecs)\""
                    } else if !v.codecs.isEmpty {
                        codecsAttr = ",CODECS=\"\(v.codecs)\""
                    } else {
                        codecsAttr = ""
                    }
                    lines.append("#EXT-X-STREAM-INF:BANDWIDTH=\(bw)\(resAttr)\(codecsAttr),AUDIO=\"yt-audio\"")
                    lines.append(videoMediaUrl)
                }
                let rawMaster = lines.joined(separator: "\n") + "\n"
                let processed = processMasterQualities(manifest: rawMaster, sessionId: sessionId, qualityIndex: qualityIndex, targetHeight: targetHeight)
                let body = Data(processed.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 0b. YouTube Adaptive fMP4 Track Media Playlist -> HLS v7 BYTERANGE VOD Playlist (parsed from ISO BMFF sidx)
            if path == "/proxy/yt-media.m3u8" {
                guard let bundle = getYoutubeBundle(ytKey) else {
                    sendPacket(fd: fd, status: 404, statusText: "Not Found", contentType: "text/plain", body: Data("YT bundle expired".utf8))
                    return
                }
                let track: YoutubeAdaptiveTrack?
                if let wanted = ytItag {
                    if bundle.audioTrack.itag == wanted {
                        track = bundle.audioTrack
                    } else {
                        track = bundle.videoTracks.first(where: { $0.itag == wanted })
                    }
                } else {
                    track = bundle.videoTracks.first
                }
                guard let track else {
                    sendPacket(fd: fd, status: 404, statusText: "Not Found", contentType: "text/plain", body: Data("YT track not found".utf8))
                    return
                }
                let cacheKey = "\(ytKey):\(track.itag)"
                var segments: [(offset: Int64, size: Int64, duration: Double)]? = nil
                stateLock.lock()
                segments = ytSidxCache[cacheKey]
                stateLock.unlock()

                if segments == nil {
                    let sidxRange = "bytes=\(track.indexStart)-\(track.indexEnd)"
                    let (sidxData, sidxResp) = try await fetchUpstreamWithRetry(
                        targetUrl: track.url.absoluteString,
                        referer: "",
                        userAgent: bundle.userAgent,
                        origin: "",
                        rangeHeader: sidxRange
                    )
                    guard (200..<300).contains(sidxResp.statusCode) else {
                        sendPacket(fd: fd, status: sidxResp.statusCode, statusText: "Upstream Error", contentType: "text/plain", body: Data())
                        return
                    }
                    let parsedSegs = Self.parseSidxSegments(data: sidxData, indexStart: track.indexStart)
                    if !parsedSegs.isEmpty {
                        stateLock.lock()
                        ytSidxCache[cacheKey] = parsedSegs
                        stateLock.unlock()
                        segments = parsedSegs
                    }
                }

                guard let segs = segments, !segs.isEmpty,
                      let mediaProxyUrl = buildProxyURL(
                          route: "/proxy/video.mp4",
                          targetUrl: track.url.absoluteString,
                          userAgent: bundle.userAgent,
                          proxyOrigin: proxyOrigin
                      )?.absoluteString else {
                    sendPacket(fd: fd, status: 502, statusText: "Bad Gateway", contentType: "text/plain", body: Data("Empty sidx".utf8))
                    return
                }

                let initLen = max(1, track.initEnd - track.initStart + 1)
                let maxDur = segs.reduce(1.0) { max($0, $1.duration) }
                let targetDur = max(1, Int(ceil(maxDur)))
                var lines: [String] = []
                lines.reserveCapacity(segs.count * 3 + 10)
                lines.append("#EXTM3U")
                lines.append("#EXT-X-VERSION:7")
                lines.append("#EXT-X-TARGETDURATION:\(targetDur)")
                lines.append("#EXT-X-MEDIA-SEQUENCE:0")
                lines.append("#EXT-X-PLAYLIST-TYPE:VOD")
                lines.append("#EXT-X-INDEPENDENT-SEGMENTS")
                lines.append("#EXT-X-MAP:URI=\"\(mediaProxyUrl)\",BYTERANGE=\"\(initLen)@\(track.initStart)\"")
                for seg in segs {
                    lines.append(String(format: "#EXTINF:%.6f,", seg.duration))
                    lines.append("#EXT-X-BYTERANGE:\(seg.size)@\(seg.offset)")
                    lines.append(mediaProxyUrl)
                }
                lines.append("#EXT-X-ENDLIST")
                let body = Data((lines.joined(separator: "\n") + "\n").utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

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
                        dashRepId: repId,
                        proxyOrigin: proxyOrigin
                    )?.absoluteString ?? ""
                }
                let processed = processMasterQualities(manifest: rawMaster, sessionId: sessionId, qualityIndex: qualityIndex, targetHeight: targetHeight)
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
                            trackKey: tk,
                            proxyOrigin: proxyOrigin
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
                            trackKey: tk,
                            proxyOrigin: proxyOrigin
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
            // Respects Admin remote film4kForceGateway kill-switch & auto-falls back to Backend gateway on direct failure!
            if let u = URL(string: targetUrl),
               BackendClient.isBackendHost(u.host),
               u.path == "/getlink/extra-play.m3u8",
               let qComps = URLComponents(url: u, resolvingAgainstBaseURL: false),
               qComps.queryItems?.first(where: { $0.name == "provider" })?.value == "film4k",
               let slug = qComps.queryItems?.first(where: { $0.name == "slug" })?.value,
               !(await BackendClient.shared.isFilm4kForceGateway()) {
                if qualityIndex == nil && targetHeight == nil {
                    Film4kResolver.clearVideoTimeline()
                }
                let ep = qComps.queryItems?.first(where: { $0.name == "ep" })?.value ?? "first"
                let f4kOrigin = await BackendClient.shared.currentFilm4kOrigin()
                if let resolved = try? await Film4kResolver.shared.resolveFilteredMasterM3u8(origin: f4kOrigin, slug: slug, ep: ep) {
                    let processed = processMasterQualities(manifest: resolved.manifest, sessionId: sessionId, qualityIndex: qualityIndex, targetHeight: targetHeight)
                    emitSubtitlesIfMaster(
                        manifest: processed,
                        baseUrl: resolved.finalUrl,
                        referer: "\(f4kOrigin)/",
                        origin: f4kOrigin,
                        userAgent: Film4kResolver.browserUA,
                        sessionId: sessionId
                    )
                    let rewritten = rewriteHlsPlaylist(
                        processed,
                        baseUrl: resolved.finalUrl,
                        referer: "\(f4kOrigin)/",
                        userAgent: Film4kResolver.browserUA,
                        origin: f4kOrigin,
                        proxyOrigin: proxyOrigin
                    )
                    let body = Data(rewritten.utf8)
                    sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                    return
                }
                // Direct Film4k failed -> fall through cleanly to Backend Worker gateway!
            }

            // 6. Direct Ok.ru highlight intercept (/hl?id=...)
            if let okruId = OkruHighlightResolver.extractOkruId(from: targetUrl),
               let okHls = await OkruHighlightResolver.shared.tryResolveMasterHls(okruId: okruId) {
                let processed = processMasterQualities(manifest: okHls.manifestText, sessionId: sessionId, qualityIndex: qualityIndex, targetHeight: targetHeight)
                emitSubtitlesIfMaster(
                    manifest: processed,
                    baseUrl: okHls.finalUrl,
                    referer: "",
                    origin: "",
                    userAgent: okHls.userAgent,
                    sessionId: sessionId
                )
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: okHls.finalUrl,
                    referer: "",
                    userAgent: okHls.userAgent,
                    origin: "",
                    proxyOrigin: proxyOrigin
                )
                let body = Data(rewritten.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 7. High-speed native streaming passthrough + in-flight fake-PNG unwrapping for HLS segments & media!
            //    Cuts TTFB on 50+ MB Film4k/VSMOV segments from 15-30s down to ~0.15s and RAM from 115MB down to ~64KB,
            //    permanently eliminating AVPlayer CoreMediaErrorDomain -12889 timeouts on iPhone/iPad/Apple TV.
            //    Also translates HEAD -> GET Range: bytes=0-0 for /proxy/video.mp4 (googlevideo.com rejects HEAD with 403!).
            let isSegmentRoute = (path == "/proxy/seg.m4s" || path == "/proxy/seg.mp4" || path == "/proxy/seg.ts")
            let isDirectVideoRoute = (path == "/proxy/video.mp4" || (path == "/proxy/media" && !targetUrl.lowercased().contains(".m3u8")))
            if isDirectVideoRoute && method == "HEAD" {
                try await handleDirectVideoHead(fd: fd, targetUrl: targetUrl, referer: referer, userAgent: ua, origin: origin)
                return
            }
            let cachedPngRange: TranslatedPngRange? = (isSegmentRoute && rangeHeader != nil)
                ? PngUnwrapper.translateRangeHeader(url: targetUrl, rangeHeader: rangeHeader!)
                : nil
            if (isSegmentRoute && (rangeHeader == nil || cachedPngRange != nil) && method == "GET") || isDirectVideoRoute {
                if try await streamSegmentWithOptionalPngUnwrap(
                    fd: fd,
                    method: method,
                    path: path,
                    targetUrl: targetUrl,
                    referer: referer,
                    userAgent: ua,
                    origin: origin,
                    rangeHeader: rangeHeader,
                    translatedPngRange: cachedPngRange
                ) {
                    return
                }
                // Never fall through to full-file RAM buffering for un-ranged /proxy/video.mp4 (prevents 300MB+ OOM/timeout!)
                if path == "/proxy/video.mp4" && rangeHeader == nil {
                    sendPacket(fd: fd, status: 502, statusText: "Bad Gateway", contentType: "text/plain", body: Data("Stream error".utf8))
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
                        dashRepId: repId,
                        proxyOrigin: proxyOrigin
                    )?.absoluteString ?? ""
                }
                let processed = processMasterQualities(manifest: rawMaster, sessionId: sessionId, qualityIndex: qualityIndex, targetHeight: targetHeight)
                let body = Data(processed.utf8)
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // Unwrap fake-PNG / APNG raWa disguised segments (VSMOV / Film4k TikTok CDN)
            var unwrapped = PngUnwrapper.unwrapIfNeeded(rawData, url: finalUrl)
            if unwrapped.isEmptyPngStub && (path == "/proxy/seg.m4s" || path == "/proxy/seg.mp4" || path == "/proxy/seg.ts") {
                if let (retryData, retryResp) = try? await fetchUpstreamWithRetry(targetUrl: targetUrl, referer: referer, userAgent: ua, origin: origin, rangeHeader: rangeHeader),
                   (200..<300).contains(retryResp.statusCode) {
                    let retryUnwrapped = PngUnwrapper.unwrapIfNeeded(retryData, url: finalUrl)
                    if !retryUnwrapped.isEmptyPngStub {
                        unwrapped = retryUnwrapped
                    }
                }
            }
            var outData = unwrapped.data
            if let detectedMime = unwrapped.detectedMime {
                contentType = detectedMime
            }
            // Never return 0-byte HTTP 200 to AVPlayer for a standalone 67B 1x1 PNG stub (triggers CoreMediaErrorDomain -12889!)
            if unwrapped.isEmptyPngStub && outData.isEmpty {
                Film4kResolver.recordPngStubSegment(url: finalUrl, stubBytes: unwrapped.stubBytes > 0 ? unwrapped.stubBytes : rawData.count)
                outData = Self.minimalEmptyMediaStub(forPath: path)
                contentType = (path == "/proxy/seg.ts") ? "video/mp2t" : "video/mp4"
            }

            let looksLikeM3u8 = isLikelyM3u8(data: outData, url: finalUrl, contentType: contentType)
            if looksLikeM3u8, let manifestStr = String(data: outData, encoding: .utf8) {
                let processed = processMasterQualities(manifest: manifestStr, sessionId: sessionId, qualityIndex: qualityIndex, targetHeight: targetHeight)
                if processed.contains("#EXT-X-MEDIA:") && processed.contains("TYPE=SUBTITLES") {
                    emitSubtitlesIfMaster(
                        manifest: processed,
                        baseUrl: finalUrl,
                        referer: referer,
                        origin: origin,
                        userAgent: ua,
                        sessionId: sessionId
                    )
                }
                if !processed.contains("#EXT-X-STREAM-INF:") && processed.contains("#EXTINF:") {
                    let lowRef = referer.lowercased()
                    let lowFinal = finalUrl.lowercased()
                    if lowRef.contains("film4k") || lowFinal.contains("film4k") || lowFinal.contains("/tt/") || Film4kResolver.isActiveFilm4kStream() {
                        Film4kResolver.registerVideoTimeline(playlistUrl: finalUrl, manifestText: processed)
                    }
                }
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: finalUrl,
                    referer: referer,
                    userAgent: ua,
                    origin: origin,
                    proxyOrigin: proxyOrigin
                )
                outData = Data(rewritten.utf8)
                contentType = "application/vnd.apple.mpegurl; charset=utf-8"
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: contentType, body: method == "HEAD" ? Data() : outData, explicitContentLength: outData.count)
                return
            }

            // Clean & normalize WebVTT / SRT subtitle responses (Cinema 3 VSMOV & Cinema 7 Film4K BOM/SRT/promo cleanup)
            let isVttRoute = path == "/proxy/sub.vtt"
                || contentType.lowercased().contains("text/vtt")
                || finalUrl.lowercased().contains(".vtt")
                || finalUrl.lowercased().contains("format=vtt")
            if isVttRoute, let subRaw = String(data: outData, encoding: .utf8) ?? String(data: outData, encoding: .isoLatin1) {
                let cleaned = WebVttParser.cleanVttText(subRaw)
                outData = Data(cleaned.utf8)
                contentType = "text/vtt; charset=utf-8"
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

    // MARK: - Direct Video HEAD -> GET Range:0-0 & ISO BMFF sidx Parser

    /// Translates AVPlayer's HEAD probe on progressive MP4 / googlevideo.com into a lightweight
    /// GET Range: bytes=0-0 probe (because googlevideo.com returns HTTP 403 to HEAD requests).
    private func handleDirectVideoHead(
        fd: Int32,
        targetUrl: String,
        referer: String,
        userAgent: String,
        origin: String
    ) async throws {
        let (_, httpResp) = try await fetchUpstreamWithRetry(
            targetUrl: targetUrl,
            referer: referer,
            userAgent: userAgent,
            origin: origin,
            rangeHeader: "bytes=0-0"
        )
        guard (200..<300).contains(httpResp.statusCode) else {
            sendPacket(fd: fd, status: httpResp.statusCode, statusText: "Upstream Error", contentType: "text/plain", body: Data())
            return
        }
        var totalLen: Int64 = -1
        if let cr = httpResp.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/") {
            let totalStr = cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if let parsed = Int64(totalStr), parsed > 0 {
                totalLen = parsed
            }
        }
        if totalLen <= 0,
           let cl = httpResp.value(forHTTPHeaderField: "Content-Length"),
           let parsed = Int64(cl.trimmingCharacters(in: .whitespaces)), parsed > 0, httpResp.statusCode == 200 {
            totalLen = parsed
        }
        let ct = httpResp.value(forHTTPHeaderField: "Content-Type") ?? "video/mp4"
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: \(ct)\r\n"
        if totalLen > 0 {
            header += "Content-Length: \(totalLen)\r\n"
        }
        header += "Accept-Ranges: bytes\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"
        _ = writeAll(fd: fd, data: Data(header.utf8))
    }

    private static func readUInt16BE(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readUInt64BE(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        (UInt64(readUInt32BE(bytes, offset)) << 32) | UInt64(readUInt32BE(bytes, offset + 4))
    }

    /// Parses an ISO BMFF `sidx` (Segment Index) box (v0 or v1) into byte-range media subsegments.
    private static func parseSidxSegments(data: Data, indexStart: Int64) -> [(offset: Int64, size: Int64, duration: Double)] {
        let bytes = data.withUnsafeBytes { Array($0) }
        let n = bytes.count
        var pos = 0
        while pos + 20 <= n {
            let boxSize = Int(readUInt32BE(bytes, pos))
            guard boxSize >= 20, pos + boxSize <= n else { break }
            // "sidx" = 0x73, 0x69, 0x64, 0x78
            if bytes[pos + 4] == 0x73 && bytes[pos + 5] == 0x69 && bytes[pos + 6] == 0x64 && bytes[pos + 7] == 0x78 {
                let version = bytes[pos + 8]
                let timescale = readUInt32BE(bytes, pos + 16)
                guard timescale > 0 else { return [] }
                var cursor = pos + 20
                let firstOffset: Int64
                if version == 0 {
                    guard cursor + 12 <= pos + boxSize else { return [] }
                    cursor += 4 // earliest_presentation_time
                    firstOffset = Int64(readUInt32BE(bytes, cursor))
                    cursor += 4
                } else {
                    guard cursor + 20 <= pos + boxSize else { return [] }
                    cursor += 8 // earliest_presentation_time
                    firstOffset = Int64(readUInt64BE(bytes, cursor))
                    cursor += 8
                }
                cursor += 2 // reserved
                let refCount = Int(readUInt16BE(bytes, cursor))
                cursor += 2

                var curOffset = indexStart + Int64(pos) + Int64(boxSize) + firstOffset
                var out: [(offset: Int64, size: Int64, duration: Double)] = []
                out.reserveCapacity(refCount)
                for _ in 0..<refCount {
                    guard cursor + 12 <= pos + boxSize else { break }
                    let w0 = readUInt32BE(bytes, cursor)
                    let w1 = readUInt32BE(bytes, cursor + 4)
                    let refType = (w0 >> 31) & 1
                    let refSize = Int64(w0 & 0x7FFF_FFFF)
                    let subDur = Double(w1) / Double(timescale)
                    cursor += 12
                    if refType == 0 && refSize > 0 && subDur > 0 {
                        out.append((offset: curOffset, size: refSize, duration: subDur))
                    }
                    curOffset += refSize
                }
                return out
            }
            pos += boxSize
        }
        return []
    }

    // MARK: - High-Speed Streaming Passthrough with In-Flight Fake-PNG Unwrapping (URLSessionDataDelegate)

    private static func minimalEmptyMediaStub(forPath path: String) -> Data {
        if path == "/proxy/seg.ts" {
            var pkt = [UInt8](repeating: 0xFF, count: 188)
            pkt[0] = 0x47; pkt[1] = 0x1F; pkt[2] = 0xFF; pkt[3] = 0x10
            return Data(pkt)
        }
        // Valid 8-byte ISO BMFF "free" atom (0 samples, clean parse on Apple CoreMedia fMP4)
        return Data([0x00, 0x00, 0x00, 0x08, 0x66, 0x72, 0x65, 0x65])
    }

    private enum StreamOutcome {
        case streamed
        case fallbackToBuffered
        case emptyPngStub(Int)
    }

    private func streamSegmentWithOptionalPngUnwrap(
        fd: Int32,
        method: String,
        path: String,
        targetUrl: String,
        referer: String,
        userAgent: String,
        origin: String,
        rangeHeader: String?,
        translatedPngRange: TranslatedPngRange? = nil
    ) async throws -> Bool {
        guard let url = URL(string: targetUrl), !BackendClient.isBackendHost(url.host) else { return false }

        let effectiveRange = translatedPngRange?.upstreamRangeHeader ?? rangeHeader

        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.httpMethod = method == "HEAD" ? "HEAD" : "GET"
            req.timeoutInterval = 45
            if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
            if !origin.isEmpty { req.setValue(origin, forHTTPHeaderField: "Origin") }
            req.setValue(userAgent.isEmpty ? Film4kResolver.browserUA : userAgent, forHTTPHeaderField: "User-Agent")
            if let effectiveRange, !effectiveRange.isEmpty { req.setValue(effectiveRange, forHTTPHeaderField: "Range") }

            let outcome = await runSingleStreamAttempt(
                fd: fd,
                method: method,
                path: path,
                targetUrl: targetUrl,
                hasRange: (effectiveRange != nil && !(effectiveRange?.isEmpty ?? true)),
                translatedPngRange: translatedPngRange,
                request: req
            )
            switch outcome {
            case .streamed:
                return true
            case .fallbackToBuffered:
                return false
            case .emptyPngStub(let stubBytes):
                if attempt == 0 { continue }
                Film4kResolver.recordPngStubSegment(url: targetUrl, stubBytes: stubBytes > 0 ? stubBytes : 67)
                let stub = Self.minimalEmptyMediaStub(forPath: path)
                let mime = (path == "/proxy/seg.ts") ? "video/mp2t" : "video/mp4"
                sendPacket(fd: fd, status: 200, statusText: "OK", contentType: mime, extraHeaders: ["Accept-Ranges": "bytes"], body: method == "HEAD" ? Data() : stub, explicitContentLength: stub.count)
                return true
            }
        }
        return false
    }

    private func runSingleStreamAttempt(
        fd: Int32,
        method: String,
        path: String,
        targetUrl: String,
        hasRange: Bool,
        translatedPngRange: TranslatedPngRange?,
        request: URLRequest
    ) async -> StreamOutcome {
        await withCheckedContinuation { cont in
            let delegate = StreamingSegmentDelegate(
                fd: fd,
                method: method,
                path: path,
                targetUrl: targetUrl,
                hasRange: hasRange,
                translatedPngRange: translatedPngRange,
                writeFn: { [weak self] data in
                    self?.writeAll(fd: fd, data: data) ?? false
                },
                completion: { outcome in
                    cont.resume(returning: outcome)
                }
            )
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 180
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            let q = OperationQueue()
            q.maxConcurrentOperationCount = 1
            q.qualityOfService = .userInitiated
            let tempSession = URLSession(configuration: cfg, delegate: delegate, delegateQueue: q)
            delegate.attachSession(tempSession)
            let task = tempSession.dataTask(with: request)
            task.resume()
        }
    }

    private final class StreamingSegmentDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let fd: Int32
        private let method: String
        private let path: String
        private let targetUrl: String
        private let hasRange: Bool
        private let translatedPngRange: TranslatedPngRange?
        private var isDirectVideo: Bool { path == "/proxy/video.mp4" }
        private let writeFn: (Data) -> Bool
        private var completion: ((StreamOutcome) -> Void)?
        private var owningSession: URLSession?

        private var statusCode: Int = 200
        private var upstreamContentType: String = "application/octet-stream"
        private var upstreamContentLength: Int64 = -1
        private var upstreamContentRange: String? = nil
        private var headBuf = Data()
        private var headerFlushed: Bool = false
        private var remainingMediaBytes: Int64? = nil
        private var abortedOutcome: StreamOutcome? = nil
        private var finished: Bool = false

        init(
            fd: Int32,
            method: String,
            path: String,
            targetUrl: String,
            hasRange: Bool,
            translatedPngRange: TranslatedPngRange?,
            writeFn: @escaping (Data) -> Bool,
            completion: @escaping (StreamOutcome) -> Void
        ) {
            self.fd = fd
            self.method = method
            self.path = path
            self.targetUrl = targetUrl
            self.hasRange = hasRange
            self.translatedPngRange = translatedPngRange
            self.writeFn = writeFn
            self.completion = completion
        }

        func attachSession(_ s: URLSession) {
            self.owningSession = s
        }

        private func finish(_ outcome: StreamOutcome) {
            guard !finished else { return }
            finished = true
            let cb = completion
            completion = nil
            owningSession?.invalidateAndCancel()
            owningSession = nil
            cb?(outcome)
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            var next = request
            if let orig = task.originalRequest {
                if let ua = orig.value(forHTTPHeaderField: "User-Agent") { next.setValue(ua, forHTTPHeaderField: "User-Agent") }
                if let ref = orig.value(forHTTPHeaderField: "Referer") { next.setValue(ref, forHTTPHeaderField: "Referer") }
                if let ori = orig.value(forHTTPHeaderField: "Origin") { next.setValue(ori, forHTTPHeaderField: "Origin") }
            }
            if !BackendClient.isBackendHost(next.url?.host) {
                next.setValue(nil, forHTTPHeaderField: "X-Device")
                next.setValue(nil, forHTTPHeaderField: "X-Access-Token")
                next.setValue(nil, forHTTPHeaderField: "X-App-Key")
                next.setValue(nil, forHTTPHeaderField: "X-App-Ts")
                next.setValue(nil, forHTTPHeaderField: "X-App-Pkg")
                next.setValue(nil, forHTTPHeaderField: "X-App-Ver")
                next.setValue(nil, forHTTPHeaderField: "X-App-Shell")
                next.setValue(nil, forHTTPHeaderField: "X-App-Proof")
            }
            completionHandler(next)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                abortedOutcome = .fallbackToBuffered
                completionHandler(.cancel)
                return
            }
            statusCode = http.statusCode
            upstreamContentType = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            upstreamContentLength = http.expectedContentLength
            upstreamContentRange = http.value(forHTTPHeaderField: "Content-Range")
            let ct = upstreamContentType.lowercased()

            // Let buffered pipeline handle retries on 4xx/5xx, playlists, XML, or HTML
            if !(200..<300).contains(statusCode)
                || ct.contains("mpegurl")
                || ct.contains("dash+xml")
                || ct.contains("text/html")
                || ct.contains("text/plain")
                || ct.contains("text/vtt")
                || ct.contains("application/json") {
                abortedOutcome = .fallbackToBuffered
                completionHandler(.cancel)
                return
            }
            if method == "HEAD" && ct.contains("image/png") {
                abortedOutcome = .fallbackToBuffered
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !finished else { dataTask.cancel(); return }
            if headerFlushed {
                if let rem = remainingMediaBytes {
                    if rem <= 0 {
                        abortedOutcome = .streamed
                        dataTask.cancel()
                        return
                    }
                    let slice: Data = Int64(data.count) > rem ? data.prefix(Int(rem)) : data
                    remainingMediaBytes = rem - Int64(slice.count)
                    if !writeFn(slice) {
                        abortedOutcome = .streamed
                        dataTask.cancel()
                        return
                    }
                    if (remainingMediaBytes ?? 0) <= 0 {
                        abortedOutcome = .streamed
                        dataTask.cancel()
                    }
                    return
                }
                if !writeFn(data) {
                    abortedOutcome = .streamed
                    dataTask.cancel()
                }
                return
            }

            headBuf.append(data)
            // Direct MP4 / YouTube fMP4 byte-ranges and pre-translated cached PNG ranges skip PNG sniffing.
            if isDirectVideo || translatedPngRange != nil {
                flushPrefixAndHeaders(dataTask: dataTask, isCompleteFile: false)
                return
            }

            let startsWithPng = headBuf.count >= 8
                && headBuf[0] == 0x89 && headBuf[1] == 0x50 && headBuf[2] == 0x4E && headBuf[3] == 0x47
                && headBuf[4] == 0x0D && headBuf[5] == 0x0A && headBuf[6] == 0x1A && headBuf[7] == 0x0A

            // For non-PNG media: flush immediately after the very first chunk (>= 16B, or any byte when Range probe)!
            // For fake-PNG disguised media: buffer up to 8 KB (only ~0.1s) so PNG header + sync offset are completely visible.
            if startsWithPng && headBuf.count < 8192 {
                return
            }
            if !startsWithPng && !hasRange && headBuf.count < 16 {
                return
            }

            flushPrefixAndHeaders(dataTask: dataTask, isCompleteFile: false)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let aborted = abortedOutcome {
                finish(aborted)
                return
            }
            if let error {
                if headerFlushed {
                    finish(.streamed)
                } else {
                    let nsErr = error as NSError
                    if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                        finish(.fallbackToBuffered)
                    } else {
                        finish(.fallbackToBuffered)
                    }
                }
                return
            }
            if !headerFlushed {
                flushPrefixAndHeaders(dataTask: task as? URLSessionDataTask, isCompleteFile: true)
                if let aborted = abortedOutcome {
                    finish(aborted)
                    return
                }
            }
            finish(.streamed)
        }

        private func flushPrefixAndHeaders(dataTask: URLSessionDataTask?, isCompleteFile: Bool) {
            // Pre-translated HTTP 206 Range resume on a cached PNG / APNG raWa segment
            if let tr = translatedPngRange {
                guard statusCode == 206 else {
                    abortedOutcome = .fallbackToBuffered
                    dataTask?.cancel()
                    return
                }
                let effectiveMime: String = (path == "/proxy/seg.ts") ? "video/mp2t" : "video/mp4"
                let clampedLen: Int64?
                if let trClamp = tr.clampedLength {
                    clampedLen = upstreamContentLength >= 0 ? min(trClamp, upstreamContentLength) : trClamp
                } else if upstreamContentLength >= 0 {
                    clampedLen = upstreamContentLength
                } else {
                    clampedLen = nil
                }
                remainingMediaBytes = clampedLen
                var header = "HTTP/1.1 206 Partial Content\r\n"
                header += "Content-Type: \(effectiveMime)\r\n"
                if let clampedLen {
                    header += "Content-Length: \(clampedLen)\r\n"
                    let endByte = tr.mediaStart + max(0, clampedLen - 1)
                    if let total = tr.mediaTotal, total > 0 {
                        header += "Content-Range: bytes \(tr.mediaStart)-\(endByte)/\(total)\r\n"
                    } else {
                        header += "Content-Range: bytes \(tr.mediaStart)-\(endByte)/*\r\n"
                    }
                }
                header += "Accept-Ranges: bytes\r\n"
                header += "Cache-Control: no-store\r\n"
                header += "Connection: close\r\n\r\n"

                headerFlushed = true
                guard writeFn(Data(header.utf8)) else {
                    abortedOutcome = .streamed
                    dataTask?.cancel()
                    return
                }
                if method != "HEAD" && !headBuf.isEmpty {
                    let toSend: Data
                    if let rem = remainingMediaBytes {
                        toSend = Int64(headBuf.count) > rem ? headBuf.prefix(Int(rem)) : headBuf
                        remainingMediaBytes = rem - Int64(toSend.count)
                    } else {
                        toSend = headBuf
                    }
                    if !toSend.isEmpty && !writeFn(toSend) {
                        abortedOutcome = .streamed
                        dataTask?.cancel()
                    } else if let rem = remainingMediaBytes, rem <= 0 {
                        abortedOutcome = .streamed
                        dataTask?.cancel()
                    }
                }
                headBuf.removeAll(keepingCapacity: false)
                return
            }

            // Check if this unexpectedly turned out to be an unmarked #EXTM3U or <MPD>
            if !isDirectVideo && headBuf.count >= 6 {
                let lead = String(data: headBuf.prefix(32), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if lead.hasPrefix("#EXTM3U") || lead.contains("<MPD") {
                    abortedOutcome = .fallbackToBuffered
                    dataTask?.cancel()
                    return
                }
            }

            let offset: Int
            let wasUnwrapped: Bool
            let effectiveMime: String
            var boundedRaWaLength: Int64? = nil
            if isDirectVideo {
                offset = 0
                wasUnwrapped = false
                effectiveMime = upstreamContentType.lowercased().contains("octet-stream") ? "video/mp4" : upstreamContentType
            } else {
                let analysis = PngUnwrapper.analyzeStreamingPrefix(headBuf, isCompleteFile: isCompleteFile, url: targetUrl)
                if analysis.isEmptyPngStub {
                    abortedOutcome = .emptyPngStub(analysis.stubBytes > 0 ? analysis.stubBytes : headBuf.count)
                    dataTask?.cancel()
                    return
                }
                offset = analysis.mediaOffset
                wasUnwrapped = analysis.wasUnwrapped
                if analysis.isRaWa && analysis.mediaLength > 0 {
                    boundedRaWaLength = analysis.mediaLength
                    remainingMediaBytes = analysis.mediaLength
                }
                if let det = analysis.detectedMime {
                    effectiveMime = det
                } else if path == "/proxy/seg.m4s" || path == "/proxy/seg.mp4" {
                    effectiveMime = "video/mp4"
                } else if path == "/proxy/seg.ts" {
                    effectiveMime = "video/mp2t"
                } else {
                    effectiveMime = upstreamContentType
                }
            }

            let finalStatus = (statusCode == 206 && !wasUnwrapped) ? 206 : 200
            let statusText = finalStatus == 206 ? "Partial Content" : "OK"
            var header = "HTTP/1.1 \(finalStatus) \(statusText)\r\n"
            header += "Content-Type: \(effectiveMime)\r\n"
            if let raWaLen = boundedRaWaLength {
                header += "Content-Length: \(raWaLen)\r\n"
            } else if method == "HEAD" {
                if upstreamContentLength >= 0 {
                    let adjusted = max(0, upstreamContentLength - Int64(offset))
                    header += "Content-Length: \(adjusted)\r\n"
                }
            } else if isCompleteFile {
                let exactLen = max(0, headBuf.count - offset)
                header += "Content-Length: \(exactLen)\r\n"
            } else if upstreamContentLength >= 0 {
                let adjusted = max(0, upstreamContentLength - Int64(offset))
                header += "Content-Length: \(adjusted)\r\n"
            }
            if finalStatus == 206, let cr = upstreamContentRange {
                header += "Content-Range: \(cr)\r\n"
            }
            header += "Accept-Ranges: bytes\r\n"
            header += "Access-Control-Allow-Origin: *\r\n"
            header += "Cache-Control: no-store\r\n"
            header += "Connection: close\r\n\r\n"

            headerFlushed = true
            guard writeFn(Data(header.utf8)) else {
                abortedOutcome = .streamed
                dataTask?.cancel()
                return
            }
            if method != "HEAD" && offset < headBuf.count {
                var payloadSlice = offset == 0 ? headBuf : headBuf.subdata(in: offset..<headBuf.count)
                if let rem = remainingMediaBytes {
                    if Int64(payloadSlice.count) > rem {
                        payloadSlice = payloadSlice.prefix(Int(rem))
                    }
                    remainingMediaBytes = rem - Int64(payloadSlice.count)
                }
                if !payloadSlice.isEmpty && !writeFn(payloadSlice) {
                    abortedOutcome = .streamed
                    dataTask?.cancel()
                } else if let rem = remainingMediaBytes, rem <= 0 {
                    abortedOutcome = .streamed
                    dataTask?.cancel()
                }
            }
            headBuf.removeAll(keepingCapacity: false)
        }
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
        var retriedClockOnce = false

        for attempt in 0..<3 {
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
                let devId = KeychainStore.shared.getOrCreateDeviceId()
                req.setValue(devId, forHTTPHeaderField: "X-Device")
                let tok = await BackendClient.shared.currentToken()
                if !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-Access-Token") }
                AppProofSigner.shared.sign(request: &req, deviceId: devId)
            }

            do {
                let (data, resp) = try await session.data(for: req)
                if isBackend { AppProofSigner.shared.syncFromResponse(resp) }
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if (200..<300).contains(http.statusCode) {
                    return (data, http)
                }
                if isBackend && http.statusCode == 403 && !retriedClockOnce,
                   let txt = String(data: data, encoding: .utf8), txt.contains("proof_clock_skew") {
                    retriedClockOnce = true
                    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let srv = (obj["serverTime"] as? NSNumber)?.int64Value {
                        AppProofSigner.shared.syncServerTime(srv)
                    }
                    continue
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

    // MARK: - Master HLS Quality Parsing, Smart Auto Ordering & Variant Filtering

    private func processMasterQualities(
        manifest: String,
        sessionId: String?,
        qualityIndex: Int?,
        targetHeight: Int? = nil
    ) -> String {
        guard manifest.contains("#EXT-X-STREAM-INF:") else { return manifest }
        // In Auto mode (no explicit quality lock), reorder variants so a crisp HD (1080p/720p H.264) stream
        // sits FIRST — Apple AVPlayer starts immediately on the first variant instead of blurry 144p (Ok.ru)
        // or 50+ MB 4K HEVC (Film4k).
        let normalized = reorderMasterVariantsForCrispStart(manifest)
        if let sid = sessionId, !sid.isEmpty, qualityIndex == nil, targetHeight == nil {
            let parsed = parseMasterVariants(from: normalized)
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
        if let qh = targetHeight, qh > 0 {
            return filterMasterPlaylist(normalized, keepVariantIndex: qualityIndex ?? -1, targetHeight: qh)
        }
        if let qi = qualityIndex, qi >= 0 {
            return filterMasterPlaylist(normalized, keepVariantIndex: qi, targetHeight: nil)
        }
        return normalized
    }

    private func extractVariantMetrics(from infLine: String) -> (minDim: Int, bandwidth: Int, isAvc: Bool) {
        var w = 0
        var h = 0
        let ns = infLine as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if let m = Self.resAttrRe.firstMatch(in: infLine, range: fullRange), m.numberOfRanges >= 3 {
            w = Int(ns.substring(with: m.range(at: 1))) ?? 0
            h = Int(ns.substring(with: m.range(at: 2))) ?? 0
        }
        var bw = 0
        if let m = Self.bwAttrRe.firstMatch(in: infLine, range: fullRange), m.numberOfRanges >= 2 {
            bw = Int(ns.substring(with: m.range(at: 1))) ?? 0
        }
        let minDim = (w > 0 && h > 0) ? min(w, h) : max(w, h)
        let low = infLine.lowercased()
        let isAvc = low.contains("avc1") || !low.contains("hev1")
        return (minDim, bw, isAvc)
    }

    private func reorderMasterVariantsForCrispStart(_ manifest: String) -> String {
        let lines = manifest.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }

        var preamble: [String] = []
        var blocks: [(lines: [String], minDim: Int, bw: Int, isAvc: Bool, origIdx: Int)] = []
        var i = 0
        var idx = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                let metrics = extractVariantMetrics(from: trimmed)
                var blk: [String] = [lines[i]]
                var j = i + 1
                while j < lines.count {
                    let nextTrim = lines[j].trimmingCharacters(in: .whitespacesAndNewlines)
                    if nextTrim.isEmpty { j += 1; continue }
                    blk.append(lines[j])
                    if !nextTrim.hasPrefix("#") {
                        i = j
                        break
                    }
                    j += 1
                }
                blocks.append((blk, metrics.minDim, metrics.bandwidth, metrics.isAvc, idx))
                idx += 1
            } else {
                preamble.append(lines[i])
            }
            i += 1
        }
        guard blocks.count > 1 else { return manifest }

        // Put crisp 720p-1080p H.264 FIRST for instant high-quality start, then higher (2K/4K), then lower (480p..144p)
        func startRank(_ b: (lines: [String], minDim: Int, bw: Int, isAvc: Bool, origIdx: Int)) -> Int {
            if b.minDim >= 700 && b.minDim <= 1200 && b.isAvc { return 0 }
            if b.minDim >= 700 && b.minDim <= 1200 { return 1 }
            if b.minDim > 1200 { return 2 }
            if b.minDim >= 450 { return 3 }
            return 4
        }
        blocks.sort { a, b in
            let ra = startRank(a), rb = startRank(b)
            if ra != rb { return ra < rb }
            if a.minDim != b.minDim {
                // Inside 720p-1080p tier, prefer 1080p unless bandwidth is huge (>15 Mbps)
                if ra == 0 {
                    if a.minDim >= 1000 && a.bw <= 14_000_000 && b.minDim < 1000 { return true }
                    if b.minDim >= 1000 && b.bw <= 14_000_000 && a.minDim < 1000 { return false }
                }
                return a.minDim > b.minDim
            }
            return a.bw > b.bw
        }

        var out = preamble
        for b in blocks {
            out.append(contentsOf: b.lines)
        }
        return out.joined(separator: "\n") + "\n"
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
                let ns = line as NSString
                let fullRange = NSRange(location: 0, length: ns.length)
                if let m = Self.resAttrRe.firstMatch(in: line, range: fullRange), m.numberOfRanges >= 3 {
                    w = Int(ns.substring(with: m.range(at: 1))) ?? 0
                    h = Int(ns.substring(with: m.range(at: 2))) ?? 0
                }
                var bw = 0
                if let m = Self.bwAttrRe.firstMatch(in: line, range: fullRange), m.numberOfRanges >= 2 {
                    bw = Int(ns.substring(with: m.range(at: 1))) ?? 0
                }
                let minDim = (w > 0 && h > 0) ? min(w, h) : max(w, h)
                let (label, shortLabel) = SubtitleSanitizer.formatQualityOptionLabels(width: w, height: h, bandwidth: bw, index: variantIdx)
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
        SubtitleSanitizer.formatQualityOptionLabels(width: 0, height: minDim, bandwidth: bandwidth, index: index)
    }

    private func filterMasterPlaylist(_ manifest: String, keepVariantIndex: Int, targetHeight: Int? = nil) -> String {
        let lines = manifest.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }

        var preamble: [String] = []
        var blocks: [(lines: [String], minDim: Int, bw: Int, isAvc: Bool, idx: Int)] = []
        var i = 0
        var variantIdx = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                let m = extractVariantMetrics(from: trimmed)
                var blk: [String] = [lines[i]]
                var j = i + 1
                while j < lines.count {
                    let nextTrim = lines[j].trimmingCharacters(in: .whitespacesAndNewlines)
                    if nextTrim.isEmpty { j += 1; continue }
                    blk.append(lines[j])
                    if !nextTrim.hasPrefix("#") {
                        i = j
                        break
                    }
                    j += 1
                }
                blocks.append((blk, m.minDim, m.bandwidth, m.isAvc, variantIdx))
                variantIdx += 1
            } else {
                preamble.append(lines[i])
            }
            i += 1
        }
        guard !blocks.isEmpty else { return manifest }

        var chosen: (lines: [String], minDim: Int, bw: Int, isAvc: Bool, idx: Int)? = nil
        if let qh = targetHeight, qh > 0 {
            // Exact or same-bucket resolution match (immune to upstream variant reordering!)
            let sameBucket = blocks.filter { b in
                Self.formatQualityLabels(minDim: b.minDim, bandwidth: b.bw, index: b.idx).1
                    == Self.formatQualityLabels(minDim: qh, bandwidth: 0, index: 0).1
            }
            if !sameBucket.isEmpty {
                chosen = sameBucket.max { a, b in
                    if a.minDim != b.minDim { return a.minDim < b.minDim }
                    return a.bw < b.bw
                }
            } else {
                // Closest resolution match
                chosen = blocks.min { abs($0.minDim - qh) < abs($1.minDim - qh) }
            }
        }
        if chosen == nil && keepVariantIndex >= 0 {
            chosen = blocks.first { $0.idx == keepVariantIndex }
        }
        guard let picked = chosen else { return manifest }
        return (preamble + picked.lines).joined(separator: "\n") + "\n"
    }

    // MARK: - Master HLS Subtitle Track Emission (Custom Viewport-Anchored Letterbox Subtitles)

    private func emitSubtitlesIfMaster(
        manifest: String,
        baseUrl: String,
        referer: String,
        origin: String,
        userAgent: String,
        sessionId: String?
    ) {
        guard let sid = sessionId, !sid.isEmpty else { return }
        let tracks = WebVttParser.extractSubtitleTracks(
            fromMasterManifest: manifest,
            baseUrl: baseUrl,
            referer: referer,
            origin: origin,
            userAgent: userAgent
        )
        guard !tracks.isEmpty else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: Self.subtitlesDetectedNotification,
                object: nil,
                userInfo: ["sid": sid, "subtitles": tracks]
            )
        }
    }

    // MARK: - HLS Rewriter

    public func rewriteHlsPlaylist(
        _ text: String,
        baseUrl: String,
        referer: String,
        userAgent: String,
        origin: String,
        proxyOrigin: String? = nil
    ) -> String {
        guard let base = URL(string: baseUrl) else { return text }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        let isFmp4Playlist = text.contains("#EXT-X-MAP:")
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
                    // Cinema 3 VSMOV uses /getlink/vsmov-play.m3u8?...&sub=vi&format=vtt — detect subtitle BEFORE /getlink/!
                    let isSubtitleSeg = low.contains(".vtt")
                        || low.contains(".srt")
                        || low.contains("format=vtt")
                        || low.contains("format=srt")
                    // Critical for AVPlayer (especially Ok.ru /vkuser.net highlights whose variant URI ends with "/video/"):
                    // ANY URI immediately following #EXT-X-STREAM-INF MUST use a .m3u8 path extension!
                    let isChildPlaylist = !isSubtitleSeg && (
                        forceChildPlaylist
                        || low.contains(".m3u8")
                        || trimmed.lowercased().contains(".m3u8")
                        || low.contains("/getlink/")
                    )
                    let route: String
                    if isSubtitleSeg { route = "/proxy/sub.vtt" }
                    else if isChildPlaylist { route = "/proxy/playlist.m3u8" }
                    else if isFmp4Playlist || low.contains(".m4s") { route = "/proxy/seg.m4s" }
                    else if low.contains(".mp4") { route = "/proxy/seg.mp4" }
                    else { route = "/proxy/seg.ts" }
                    if let proxied = buildProxyURL(
                        route: route,
                        targetUrl: resolved,
                        referer: referer,
                        userAgent: userAgent,
                        origin: origin,
                        proxyOrigin: proxyOrigin
                    ) {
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
                line = rewriteUriAttr(
                    in: line,
                    base: base,
                    referer: referer,
                    userAgent: userAgent,
                    origin: origin,
                    proxyOrigin: proxyOrigin
                )
            }
            out.append(line)
        }
        return out.joined(separator: "\n") + "\n"
    }

    private func rewriteUriAttr(
        in line: String,
        base: URL,
        referer: String,
        userAgent: String,
        origin: String,
        proxyOrigin: String? = nil
    ) -> String {
        let ns = line as NSString
        let matches = Self.uriAttrRe.matches(in: line, range: NSRange(location: 0, length: ns.length))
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
            let lowRes = resolved.lowercased()
            let route: String
            if lowRes.contains("format=vtt") || lowRes.contains("format=srt") || lowRes.hasSuffix(".vtt") || lowRes.hasSuffix(".srt") {
                route = "/proxy/sub.vtt"
            } else if isMediaTag || lowRes.contains(".m3u8") {
                route = "/proxy/playlist.m3u8"
            } else if isMapTag {
                route = "/proxy/seg.mp4"
            } else if isKeyTag {
                route = "/proxy/key.bin"
            } else {
                route = "/proxy/media"
            }
            if let proxied = buildProxyURL(
                route: route,
                targetUrl: resolved,
                referer: referer,
                userAgent: userAgent,
                origin: origin,
                proxyOrigin: proxyOrigin
            ),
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
        let targetHeight: Int?
        let ytKey: String
        let ytItag: Int?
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

        let ytKey = params["ytk"] ?? ""
        let ytItag = params["itag"].flatMap { Int($0) }
        let isYtRoute = (path == "/proxy/yt-master.m3u8" || path == "/proxy/yt-media.m3u8")

        let targetUrl: String
        if let uB64 = params["u"], let decoded = Self.b64uDecode(uB64), !decoded.isEmpty {
            targetUrl = decoded
        } else if let rawU = params["url"]?.removingPercentEncoding, !rawU.isEmpty {
            targetUrl = rawU
        } else if isYtRoute && !ytKey.isEmpty {
            targetUrl = ""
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
        let qh = params["qh"].flatMap { Int($0) }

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
            qualityIndex: qi,
            targetHeight: qh,
            ytKey: ytKey,
            ytItag: ytItag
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
        header += "Access-Control-Allow-Origin: *\r\n"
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
            // Never leak X-Device / X-Access-Token / X-App-* proof headers to external third-party streaming CDNs!
            if !BackendClient.isBackendHost(next.url?.host) {
                next.setValue(nil, forHTTPHeaderField: "X-Device")
                next.setValue(nil, forHTTPHeaderField: "X-Access-Token")
                next.setValue(nil, forHTTPHeaderField: "X-App-Key")
                next.setValue(nil, forHTTPHeaderField: "X-App-Ts")
                next.setValue(nil, forHTTPHeaderField: "X-App-Pkg")
                next.setValue(nil, forHTTPHeaderField: "X-App-Ver")
                next.setValue(nil, forHTTPHeaderField: "X-App-Shell")
                next.setValue(nil, forHTTPHeaderField: "X-App-Proof")
            }
            completionHandler(next)
        }
    }
}

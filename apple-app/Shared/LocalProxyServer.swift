import Foundation
import Network

/// Pure-Swift HTTP/1.1 loopback media proxy running on 127.0.0.1:<ephemeralPort> via Apple Network.framework.
/// Gives Apple AVPlayer full support for:
///  - Custom HTTP headers (Referer, Origin, User-Agent, X-Device, X-Access-Token)
///  - Direct Rap Phim 7 (film4k) resolution + Vietnamese subtitle cleanup ("Phụ đề VN")
///  - Direct Ok.ru highlight adaptive HLS resolution
///  - Automatic fake-PNG / 67-byte PNG stub unwrapping on disguised TS/fMP4 segments
///  - HTTP 206 Byte-Range requests & automatic transient retry
public final class LocalProxyServer: @unchecked Sendable {
    public static let shared = LocalProxyServer()
    public static let qualitiesDetectedNotification = Notification.Name("app.luxubu.localproxy.qualitiesDetected")

    private let queue = DispatchQueue(label: "app.luxubu.localproxy", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()
    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 16
        cfg.timeoutIntervalForResource = 60
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    public var port: UInt16 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return boundPort
    }

    public func startIfNeeded() {
        stateLock.lock()
        if listener != nil && boundPort > 0 {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            let newListener = try NWListener(using: params)

            let sem = DispatchSemaphore(value: 0)
            var signaled = false

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let p = newListener.port?.rawValue {
                        self.stateLock.lock()
                        self.boundPort = p
                        self.stateLock.unlock()
                    }
                    if !signaled { signaled = true; sem.signal() }
                case .failed:
                    self.stateLock.lock()
                    self.listener = nil
                    self.boundPort = 0
                    self.stateLock.unlock()
                    if !signaled { signaled = true; sem.signal() }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }

            stateLock.lock()
            self.listener = newListener
            stateLock.unlock()

            newListener.start(queue: queue)
            _ = sem.wait(timeout: .now() + 2.0)
        } catch {
            // Will retry on next playback attempt
        }
    }

    public func buildProxyURL(
        targetUrl: String,
        referer: String = "",
        userAgent: String = "",
        origin: String = "",
        isPlaylistHint: Bool = false,
        sessionId: String? = nil,
        qualityIndex: Int? = nil
    ) -> URL? {
        startIfNeeded()
        let p = self.port
        guard p > 0 else { return URL(string: targetUrl) }

        // Keep .m3u8 extension on proxy path so AVPlayer recognizes HLS immediately without extra probing!
        let pathExt = isPlaylistHint || targetUrl.lowercased().contains(".m3u8") ? "/proxy/stream.m3u8" : "/proxy/media"
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(p)
        comps.path = pathExt
        var q: [URLQueryItem] = [URLQueryItem(name: "url", value: targetUrl)]
        if !referer.isEmpty { q.append(URLQueryItem(name: "ref", value: referer)) }
        if !userAgent.isEmpty { q.append(URLQueryItem(name: "ua", value: userAgent)) }
        if !origin.isEmpty { q.append(URLQueryItem(name: "ori", value: origin)) }
        if let sid = sessionId, !sid.isEmpty { q.append(URLQueryItem(name: "sid", value: sid)) }
        if let qi = qualityIndex, qi >= 0 { q.append(URLQueryItem(name: "qi", value: String(qi))) }
        comps.queryItems = q
        return comps.url
    }

    // MARK: - HTTP Connection Handling

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveRequestHeaders(conn: conn, buffer: Data())
    }

    private func receiveRequestHeaders(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if let error {
                _ = error
                conn.cancel()
                return
            }
            var acc = buffer
            if let data { acc.append(data) }

            let headerEnd = Data([0x0D, 0x0A, 0x0D, 0x0A])
            if let range = acc.range(of: headerEnd) {
                let headerData = acc.subdata(in: 0..<range.lowerBound)
                if let headerStr = String(data: headerData, encoding: .utf8) {
                    Task {
                        await self.processHttpRequest(headerStr: headerStr, conn: conn)
                    }
                } else {
                    self.sendResponse(conn: conn, status: 400, statusText: "Bad Request", contentType: "text/plain", body: Data())
                }
                return
            }

            if isComplete || acc.count > 65536 {
                conn.cancel()
                return
            }
            self.receiveRequestHeaders(conn: conn, buffer: acc)
        }
    }

    private func processHttpRequest(headerStr: String, conn: NWConnection) async {
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else {
            sendResponse(conn: conn, status: 400, statusText: "Bad Request", contentType: "text/plain", body: Data())
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(conn: conn, status: 400, statusText: "Bad Request", contentType: "text/plain", body: Data())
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

        guard let comps = URLComponents(string: "http://127.0.0.1\(rawTarget)"),
              comps.path.hasPrefix("/proxy"),
              let targetUrl = comps.queryItems?.first(where: { $0.name == "url" })?.value,
              !targetUrl.isEmpty else {
            sendResponse(conn: conn, status: 404, statusText: "Not Found", contentType: "text/plain", body: Data())
            return
        }

        let referer = comps.queryItems?.first(where: { $0.name == "ref" })?.value ?? ""
        let ua = comps.queryItems?.first(where: { $0.name == "ua" })?.value ?? ""
        let origin = comps.queryItems?.first(where: { $0.name == "ori" })?.value ?? ""
        let sessionId = comps.queryItems?.first(where: { $0.name == "sid" })?.value
        let qualityIndex = comps.queryItems?.first(where: { $0.name == "qi" })?.value.flatMap { Int($0) }
        let rangeHeader = reqHeaders["range"]

        do {
            // 1. Direct Film4k intercept (/getlink/extra-play.m3u8?provider=film4k&slug=...)
            if let u = URL(string: targetUrl),
               BackendClient.isBackendHost(u.host),
               u.path == "/getlink/extra-play.m3u8",
               let qComps = URLComponents(url: u, resolvingAgainstBaseURL: false),
               qComps.queryItems?.first(where: { $0.name == "provider" })?.value == "film4k",
               let slug = qComps.queryItems?.first(where: { $0.name == "slug" })?.value {
                let ep = qComps.queryItems?.first(where: { $0.name == "ep" })?.value ?? "first"
                let f4kOrigin = await BackendClient.shared.currentFilm4kOrigin()
                let resolved = try await Film4kResolver.shared.resolveFilteredMasterM3u8(origin: f4kOrigin, slug: slug, ep: ep)
                let processed = processMasterQualities(
                    manifest: resolved.manifest,
                    sessionId: sessionId,
                    qualityIndex: qualityIndex
                )
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: resolved.finalUrl,
                    referer: "\(f4kOrigin)/",
                    userAgent: Film4kResolver.browserUA,
                    origin: f4kOrigin
                )
                let body = Data(rewritten.utf8)
                sendResponse(conn: conn, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 2. Direct Ok.ru highlight intercept (/hl?id=...)
            if let okruId = OkruHighlightResolver.extractOkruId(from: targetUrl),
               let okHls = await OkruHighlightResolver.shared.tryResolveMasterHls(okruId: okruId) {
                let processed = processMasterQualities(
                    manifest: okHls.manifestText,
                    sessionId: sessionId,
                    qualityIndex: qualityIndex
                )
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: okHls.finalUrl,
                    referer: "",
                    userAgent: okHls.userAgent,
                    origin: ""
                )
                let body = Data(rewritten.utf8)
                sendResponse(conn: conn, status: 200, statusText: "OK", contentType: "application/vnd.apple.mpegurl; charset=utf-8", body: method == "HEAD" ? Data() : body, explicitContentLength: body.count)
                return
            }

            // 3. Generic upstream fetch with retry + backend auth headers + PNG unwrapping + HLS rewrite
            let (rawData, httpResp) = try await fetchUpstreamWithRetry(
                targetUrl: targetUrl,
                referer: referer,
                userAgent: ua,
                origin: origin,
                rangeHeader: rangeHeader
            )

            let finalUrl = httpResp.url?.absoluteString ?? targetUrl
            var contentType = httpResp.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"

            // Check if response is an HLS playlist (or disguised PNG wrapping HLS/VTT/TS/fMP4)
            let unwrapped = PngUnwrapper.unwrapIfNeeded(rawData)
            var outData = unwrapped.data
            if let detectedMime = unwrapped.detectedMime {
                contentType = detectedMime
            }

            let looksLikeM3u8 = isLikelyM3u8(data: outData, url: finalUrl, contentType: contentType)
            if looksLikeM3u8, let manifestStr = String(data: outData, encoding: .utf8) {
                let processed = processMasterQualities(
                    manifest: manifestStr,
                    sessionId: sessionId,
                    qualityIndex: qualityIndex
                )
                let rewritten = rewriteHlsPlaylist(
                    processed,
                    baseUrl: finalUrl,
                    referer: referer,
                    userAgent: ua,
                    origin: origin
                )
                outData = Data(rewritten.utf8)
                contentType = "application/vnd.apple.mpegurl; charset=utf-8"
                sendResponse(conn: conn, status: 200, statusText: "OK", contentType: contentType, body: method == "HEAD" ? Data() : outData, explicitContentLength: outData.count)
                return
            }

            // Handle Range slicing cleanly when unwrapped modified byte length or upstream returned 200 for a Range request
            if let rangeHeader, let slice = sliceForRange(data: outData, rangeHeader: rangeHeader), httpResp.statusCode == 200 || unwrapped.wasUnwrapped {
                let extra = [
                    "Content-Range": "bytes \(slice.start)-\(slice.end)/\(outData.count)",
                    "Accept-Ranges": "bytes"
                ]
                sendResponse(
                    conn: conn,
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
            sendResponse(
                conn: conn,
                status: httpResp.statusCode,
                statusText: statusText,
                contentType: contentType,
                extraHeaders: extraHeaders,
                body: method == "HEAD" ? Data() : outData,
                explicitContentLength: outData.count
            )
        } catch {
            sendResponse(conn: conn, status: 502, statusText: "Bad Gateway", contentType: "text/plain; charset=utf-8", body: Data("Upstream proxy error".utf8))
        }
    }

    private func fetchUpstreamWithRetry(
        targetUrl: String,
        referer: String,
        userAgent: String,
        origin: String,
        rangeHeader: String?
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: targetUrl) else { throw URLError(.badURL) }
        var attemptUrl = url

        // Rewrite backend host to currently active host (Primary or Standby)
        if BackendClient.isBackendHost(url.host) {
            let active = await BackendClient.shared.currentActiveHost()
            let pq = url.path + (url.query.map { "?\($0)" } ?? "")
            if let switched = URL(string: "https://\(active)\(pq)") {
                attemptUrl = switched
            }
        }

        var lastErr: Error?
        for attempt in 0..<2 {
            var req = URLRequest(url: attemptUrl)
            req.httpMethod = "GET"
            req.timeoutInterval = attempt == 0 ? 14 : 20
            if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
            if !origin.isEmpty { req.setValue(origin, forHTTPHeaderField: "Origin") }
            if !userAgent.isEmpty {
                req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            } else {
                req.setValue(Film4kResolver.browserUA, forHTTPHeaderField: "User-Agent")
            }
            if let rangeHeader, !rangeHeader.isEmpty {
                req.setValue(rangeHeader, forHTTPHeaderField: "Range")
            }
            if BackendClient.isBackendHost(attemptUrl.host) {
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
                if attempt == 0 && (http.statusCode >= 500 || http.statusCode == 429) {
                    // On backend failure, retry on the alternate host
                    if BackendClient.isBackendHost(attemptUrl.host) {
                        let alt = (attemptUrl.host?.lowercased() == BackendClient.primaryHost) ? BackendClient.standbyHost : BackendClient.primaryHost
                        let pq = attemptUrl.path + (attemptUrl.query.map { "?\($0)" } ?? "")
                        if let altUrl = URL(string: "https://\(alt)\(pq)") { attemptUrl = altUrl }
                    }
                    continue
                }
                return (data, http)
            } catch {
                lastErr = error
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
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                let attrs = line
                var w = 0
                var h = 0
                if let resRange = attrs.range(of: #"RESOLUTION=(\d+)x(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
                    let resStr = String(attrs[resRange])
                    let digits = resStr.replacingOccurrences(of: "RESOLUTION=", with: "", options: .caseInsensitive)
                    let parts = digits.split(separator: "x")
                    if parts.count == 2 {
                        w = Int(parts[0]) ?? 0
                        h = Int(parts[1]) ?? 0
                    }
                }
                var bw = 0
                if let bwRange = attrs.range(of: #"(?:^|,)BANDWIDTH=(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
                    let bwStr = String(attrs[bwRange]).replacingOccurrences(of: ",", with: "")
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
            i += 1
        }

        guard !rawVariants.isEmpty else { return [.auto] }

        // Deduplicate identical labels (keep highest bandwidth per resolution) and sort highest -> lowest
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

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if !trimmed.hasPrefix("#") {
                if let resolved = URL(string: trimmed, relativeTo: base)?.absoluteString {
                    let isChildPlaylist = resolved.lowercased().contains(".m3u8")
                        || trimmed.lowercased().contains(".m3u8")
                        || resolved.contains("/getlink/")
                    if let proxied = buildProxyURL(targetUrl: resolved, referer: referer, userAgent: userAgent, origin: origin, isPlaylistHint: isChildPlaylist) {
                        out.append(proxied.absoluteString)
                        continue
                    }
                }
                out.append(trimmed)
                continue
            }

            var line = trimmed
            if line.uppercased().hasPrefix("#EXT-X-MEDIA:") {
                line = Film4kResolver.cleanBrandFromMediaName(line)
            }

            // Rewrite URI="..." attributes inside #EXT-X-MEDIA, #EXT-X-KEY, #EXT-X-MAP, #EXT-X-I-FRAME-STREAM-INF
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

        let isMediaTag = line.uppercased().hasPrefix("#EXT-X-MEDIA:")
        var result = line
        for m in matches.reversed() {
            let rawUri = ns.substring(with: m.range(at: 1))
            if rawUri.lowercased().hasPrefix("data:") { continue }
            guard let resolved = URL(string: rawUri, relativeTo: base)?.absoluteString else { continue }
            let isM3u = isMediaTag || resolved.lowercased().contains(".m3u8")
            if let proxied = buildProxyURL(targetUrl: resolved, referer: referer, userAgent: userAgent, origin: origin, isPlaylistHint: isM3u),
               let r = Range(m.range(at: 0), in: result) {
                result.replaceSubrange(r, with: "URI=\"\(proxied.absoluteString)\"")
            }
        }
        return result
    }

    private func isLikelyM3u8(data: Data, url: String, contentType: String) -> Bool {
        if data.count > 4 * 1024 * 1024 { return false }
        let head = String(data: data.prefix(64), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if head.hasPrefix("#EXTM3U") { return true }
        let ct = contentType.lowercased()
        if ct.contains("mpegurl") && head.contains("#EXT") { return true }
        if url.lowercased().contains(".m3u8") && head.contains("#EXT") { return true }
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

    private func sendResponse(
        conn: NWConnection,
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

        var packet = Data(header.utf8)
        if !body.isEmpty { packet.append(body) }

        conn.send(content: packet, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}

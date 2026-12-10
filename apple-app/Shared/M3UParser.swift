import Foundation

public struct ParsedM3U: Sendable {
    public let groups: [String]
    public let channels: [ChannelItem]
    public let byGroup: [String: [ChannelItem]]
}

public enum M3UParser {
    public static func parse(_ raw: String) -> ParsedM3U {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        var channels: [ChannelItem] = []
        channels.reserveCapacity(min(lines.count / 2, 1024))

        var pendingName = ""
        var pendingLogo = ""
        var pendingGroup = "Khác"
        var pendingId = ""
        var pendingEpisodesUrl: String? = nil
        var pendingReferer = ""
        var pendingOrigin = ""
        var pendingUa = ""
        var pendingManifestType = ""
        var pendingLicenseType = ""
        var pendingClearKey = ""
        var hasInf = false

        var indexCounter = 0

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTINF:") {
                hasInf = true
                pendingReferer = ""
                pendingOrigin = ""
                pendingUa = ""
                pendingManifestType = ""
                pendingLicenseType = ""
                pendingClearKey = ""

                let attrsPart: String
                if let commaIdx = findTitleComma(in: line) {
                    attrsPart = String(line[line.startIndex..<commaIdx])
                    pendingName = String(line[line.index(after: commaIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    attrsPart = line
                    pendingName = ""
                }

                let attrs = extractAttributes(attrsPart)
                pendingId = attrs["tvg-id"] ?? ""
                pendingLogo = attrs["tvg-logo"] ?? ""
                let grp = (attrs["group-title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                pendingGroup = grp.isEmpty ? "Khác" : grp
                let ep = (attrs["episodes-url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                pendingEpisodesUrl = ep.isEmpty ? nil : ep
                continue
            }

            if line.hasPrefix("#EXTVLCOPT:") {
                let val = String(line.dropFirst("#EXTVLCOPT:".count)).trimmingCharacters(in: .whitespaces)
                let lower = val.lowercased()
                if lower.hasPrefix("http-referrer=") {
                    pendingReferer = String(val.dropFirst("http-referrer=".count)).trimmingCharacters(in: .whitespaces)
                } else if lower.hasPrefix("http-user-referer=") {
                    pendingReferer = String(val.dropFirst("http-user-referer=".count)).trimmingCharacters(in: .whitespaces)
                } else if lower.hasPrefix("http-referer=") {
                    pendingReferer = String(val.dropFirst("http-referer=".count)).trimmingCharacters(in: .whitespaces)
                } else if lower.hasPrefix("http-origin=") {
                    pendingOrigin = String(val.dropFirst("http-origin=".count)).trimmingCharacters(in: .whitespaces)
                } else if lower.hasPrefix("http-user-agent=") {
                    pendingUa = String(val.dropFirst("http-user-agent=".count)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }

            if line.hasPrefix("#KODIPROP:") {
                let val = String(line.dropFirst("#KODIPROP:".count)).trimmingCharacters(in: .whitespaces)
                let lower = val.lowercased()
                if lower.hasPrefix("inputstream.adaptive.manifest_type=") {
                    pendingManifestType = String(val.dropFirst("inputstream.adaptive.manifest_type=".count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                } else if lower.hasPrefix("inputstream.adaptive.license_type=") {
                    pendingLicenseType = String(val.dropFirst("inputstream.adaptive.license_type=".count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                } else if lower.hasPrefix("inputstream.adaptive.license_key=") {
                    let rawKey = String(val.dropFirst("inputstream.adaptive.license_key=".count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    pendingClearKey = normalizeClearKey(rawKey)
                }
                continue
            }

            if line.hasPrefix("#EXTHTTP:") {
                let jsonStr = String(line.dropFirst("#EXTHTTP:".count)).trimmingCharacters(in: .whitespaces)
                if let data = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    for (k, v) in obj {
                        guard let sv = v as? String else { continue }
                        switch k.lowercased() {
                        case "referer", "referrer": pendingReferer = sv
                        case "origin": pendingOrigin = sv
                        case "user-agent": pendingUa = sv
                        default: break
                        }
                    }
                }
                continue
            }

            if line.hasPrefix("#") { continue }

            if hasInf || line.lowercased().hasPrefix("http://") || line.lowercased().hasPrefix("https://") {
                indexCounter += 1
                var cleanUrl = line
                var ref = pendingReferer
                var ori = pendingOrigin
                var ua = pendingUa

                // Support optional Kodi/VLC pipe headers: https://...m3u8|User-Agent=...&Referer=...
                if let pipeIdx = cleanUrl.firstIndex(of: "|") {
                    let tail = String(cleanUrl[cleanUrl.index(after: pipeIdx)...])
                    cleanUrl = String(cleanUrl[..<pipeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    for part in tail.split(separator: "&") {
                        let kv = part.split(separator: "=", maxSplits: 1)
                        guard kv.count == 2 else { continue }
                        let k = String(kv[0]).trimmingCharacters(in: .whitespaces).lowercased()
                        let v = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                        switch k {
                        case "referer", "referrer": if ref.isEmpty { ref = v }
                        case "origin": if ori.isEmpty { ori = v }
                        case "user-agent": if ua.isEmpty { ua = v }
                        default: break
                        }
                    }
                }

                let name = pendingName.isEmpty ? "Kênh #\(indexCounter)" : pendingName
                let isInfo = pendingId.hasPrefix("info-")
                    || cleanUrl.contains("/info/logo.jpg")
                    || pendingGroup.uppercased().contains("LUXUBU TV")
                let itemId = pendingId.isEmpty ? "ch-\(indexCounter)-\(cleanUrl.hashValue)" : "\(pendingId)-\(indexCounter)"
                channels.append(
                    ChannelItem(
                        id: itemId,
                        name: name,
                        url: cleanUrl,
                        logo: pendingLogo,
                        group: pendingGroup,
                        episodesUrl: pendingEpisodesUrl,
                        referer: ref,
                        origin: ori,
                        userAgent: ua,
                        isInfoCard: isInfo,
                        manifestType: pendingManifestType,
                        licenseType: pendingLicenseType,
                        clearKeyHex: pendingClearKey
                    )
                )
                hasInf = false
                pendingName = ""
                pendingLogo = ""
                pendingGroup = "Khác"
                pendingId = ""
                pendingEpisodesUrl = nil
                pendingReferer = ""
                pendingOrigin = ""
                pendingUa = ""
                pendingManifestType = ""
                pendingLicenseType = ""
                pendingClearKey = ""
            }
        }

        var groups: [String] = []
        var seen = Set<String>()
        var byGroup: [String: [ChannelItem]] = [:]
        for ch in channels {
            if seen.insert(ch.group).inserted {
                groups.append(ch.group)
            }
            byGroup[ch.group, default: []].append(ch)
        }
        return ParsedM3U(groups: groups, channels: channels, byGroup: byGroup)
    }

    /// Normalizes Kodi ClearKey definitions into canonical "kidHex:keyHex,..." form.
    /// Supports both "kidHex:keyHex" pairs AND JWK JSON {"keys":[{"kty":"oct","k":"...","kid":"..."}]}.
    public static func normalizeClearKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if trimmed.hasPrefix("{") {
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let keys = obj["keys"] as? [[String: Any]] {
                var pairs: [String] = []
                for entry in keys {
                    guard let kB64 = entry["k"] as? String,
                          let kidB64 = entry["kid"] as? String,
                          let kData = decodeBase64Flexible(kB64), kData.count == 16,
                          let kidData = decodeBase64Flexible(kidB64), kidData.count == 16 else { continue }
                    pairs.append("\(hexString(kidData)):\(hexString(kData))")
                }
                if !pairs.isEmpty { return pairs.joined(separator: ",") }
            }
            return ""
        }

        // Standard "kidHex:keyHex" (or multiple separated by comma/semicolon)
        var pairs: [String] = []
        for token in trimmed.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let parts = token.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let kid = String(parts[0]).replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces).lowercased()
            let key = String(parts[1]).replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces).lowercased()
            if kid.count == 32 && key.count == 32 {
                pairs.append("\(kid):\(key)")
            }
        }
        return pairs.joined(separator: ",")
    }

    private static func decodeBase64Flexible(_ raw: String) -> Data? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 { s += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: s)
    }

    private static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func findTitleComma(in line: String) -> String.Index? {
        var inQuotes = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                return idx
            }
            idx = line.index(after: idx)
        }
        return nil
    }

    private static func extractAttributes(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        let pattern = #"([a-zA-Z0-9_-]+)="([^"]*)""#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for m in matches where m.numberOfRanges >= 3 {
            let k = ns.substring(with: m.range(at: 1)).lowercased()
            let v = ns.substring(with: m.range(at: 2))
            out[k] = v
        }
        return out
    }
}

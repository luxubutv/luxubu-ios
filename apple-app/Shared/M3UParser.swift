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
                if val.lowercased().hasPrefix("http-referrer=") {
                    pendingReferer = String(val.dropFirst("http-referrer=".count)).trimmingCharacters(in: .whitespaces)
                } else if val.lowercased().hasPrefix("http-origin=") {
                    pendingOrigin = String(val.dropFirst("http-origin=".count)).trimmingCharacters(in: .whitespaces)
                } else if val.lowercased().hasPrefix("http-user-agent=") {
                    pendingUa = String(val.dropFirst("http-user-agent=".count)).trimmingCharacters(in: .whitespaces)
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
                let cleanUrl = line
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
                        referer: pendingReferer,
                        origin: pendingOrigin,
                        userAgent: pendingUa,
                        isInfoCard: isInfo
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

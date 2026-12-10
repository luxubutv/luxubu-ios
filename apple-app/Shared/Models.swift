import Foundation

public struct AccessResponse: Decodable, Sendable {
    public let ok: Bool
    public let updateRequired: Bool?
    public let updateAvailable: Bool?
    public let activationRequired: Bool?
    public let token: String?
    public let expires: Int64?
    public let serverTime: Int64?
    public let tier: String?
    public let sessionType: String?
    public let credentialType: String?
    public let activationMode: String?
    public let policyMode: String?
    public let accessStatus: String?
    public let homeTitle: String?
    public let message: String?
    public let announcement: AnnouncementPayload?
    public let iosUpdate: IosUpdatePayload?
    public let tvosUpdate: IosUpdatePayload?

    public func formattedLicenseExpiry() -> String {
        let sess = (sessionType ?? "").lowercased()
        if sess == "paid", let exp = expires, exp > 0 {
            let expDate = Date(timeIntervalSince1970: TimeInterval(exp))
            let df = DateFormatter()
            df.locale = Locale(identifier: "vi_VN")
            df.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh") ?? TimeZone(secondsFromGMT: 7 * 3600)
            df.dateFormat = "dd/MM/yyyy HH:mm"
            let dateStr = df.string(from: expDate)
            let refNow = (serverTime ?? 0) > 0 ? Int64(serverTime!) : Int64(Date().timeIntervalSince1970)
            let remSec = exp - refNow
            if remSec <= 0 {
                return "\(dateStr) (đã hết hạn)"
            }
            let remDays = remSec / 86400
            if remDays >= 1 {
                return "\(dateStr) (còn \(remDays) ngày)"
            }
            let remHours = max(1, (remSec + 3599) / 3600)
            return "\(dateStr) (còn \(remHours) giờ)"
        }
        if ok && (sess == "guest" || (activationMode ?? "").lowercased() == "free") {
            return "Miễn phí (chưa gắn key)"
        }
        return ok ? "Đang hoạt động" : "Chưa kích hoạt / Hết hạn"
    }
}

public struct AnnouncementPayload: Decodable, Sendable {
    public let enabled: Bool?
    public let title: String?
    public let message: String?
}

public struct IosUpdatePayload: Decodable, Sendable {
    public let ok: Bool?
    public let enabled: Bool?
    public let versionCode: Int?
    public let versionName: String?
    public let url: String?
    public let tipaUrl: String?
    public let sourceUrl: String?
    public let appPageUrl: String?
    public let sha256: String?
    public let releaseNotes: String?
    public let updateAvailable: Bool?
}

public struct SourceItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let url: String
    public let isFilm4k: Bool
    public let isMovie: Bool
    public let isSports: Bool
    public let isTivi: Bool
    public let isYoutube: Bool
    public let searchUrl: String?

    public init(
        id: String,
        name: String,
        url: String,
        isFilm4k: Bool = false,
        isMovie: Bool = false,
        isSports: Bool = false,
        isTivi: Bool = false,
        isYoutube: Bool = false,
        searchUrl: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.isFilm4k = isFilm4k
        self.isMovie = isMovie
        self.isSports = isSports
        self.isTivi = isTivi
        self.isYoutube = isYoutube
        self.searchUrl = searchUrl
    }
}

public struct ChannelItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let url: String
    public let logo: String
    public let group: String
    public let episodesUrl: String?
    public let referer: String
    public let origin: String
    public let userAgent: String
    public let isInfoCard: Bool
    public let manifestType: String
    public let licenseType: String
    public let clearKeyHex: String

    public init(
        id: String,
        name: String,
        url: String,
        logo: String,
        group: String,
        episodesUrl: String? = nil,
        referer: String = "",
        origin: String = "",
        userAgent: String = "",
        isInfoCard: Bool = false,
        manifestType: String = "",
        licenseType: String = "",
        clearKeyHex: String = ""
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.logo = logo
        self.group = group
        self.episodesUrl = episodesUrl
        self.referer = referer
        self.origin = origin
        self.userAgent = userAgent
        self.isInfoCard = isInfoCard
        self.manifestType = manifestType
        self.licenseType = licenseType
        self.clearKeyHex = clearKeyHex
    }

    enum CodingKeys: String, CodingKey {
        case id, name, url, logo, group, episodesUrl, referer, origin, userAgent, isInfoCard, manifestType, licenseType, clearKeyHex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        logo = try c.decodeIfPresent(String.self, forKey: .logo) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? "Khác"
        episodesUrl = try c.decodeIfPresent(String.self, forKey: .episodesUrl)
        referer = try c.decodeIfPresent(String.self, forKey: .referer) ?? ""
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        userAgent = try c.decodeIfPresent(String.self, forKey: .userAgent) ?? ""
        isInfoCard = try c.decodeIfPresent(Bool.self, forKey: .isInfoCard) ?? false
        manifestType = try c.decodeIfPresent(String.self, forKey: .manifestType) ?? ""
        licenseType = try c.decodeIfPresent(String.self, forKey: .licenseType) ?? ""
        clearKeyHex = try c.decodeIfPresent(String.self, forKey: .clearKeyHex) ?? ""
    }

    public var isDashOrClearKey: Bool {
        let mt = manifestType.lowercased()
        if mt == "mpd" || mt == "dash" { return true }
        if !clearKeyHex.isEmpty { return true }
        let u = url.lowercased()
        return u.contains(".mpd") || u.contains("/mpd.php") || u.contains("dash_drm")
    }

    public var isSportsSeekable: Bool {
        let g = group.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if g.contains("high light") || g.contains("highlight") || g.contains("full match") || g.contains("fullmatch") {
            return true
        }
        let u = url.lowercased()
        return u.contains("/hl?id=") || u.contains("xoilac-fullmatch") || u.contains("highlight")
    }
}

public struct EpisodeItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let server: String
    public let url: String

    public init(id: String = UUID().uuidString, name: String, server: String, url: String) {
        self.id = id
        self.name = name
        self.server = server
        self.url = url
    }
}

public struct WatchFilmDetail: Sendable {
    public let title: String
    public let poster: String
    public let episodes: [EpisodeItem]
    public let firstUrl: String
}

public struct MovieSearchItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let slug: String
    public let name: String
    public let poster: String
    public let lang: String
    public let year: String
    public let episodesUrl: String
    public let playUrl: String
}

public struct ResumeRecord: Codable, Sendable {
    public let key: String
    public let title: String
    public let poster: String
    public let url: String
    public let episodeName: String?
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let updatedAt: TimeInterval
}

public struct FavoriteRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let sourceId: String
    public let name: String
    public let url: String
    public let logo: String
    public let group: String
    public let episodesUrl: String?
    public let referer: String
    public let origin: String
    public let userAgent: String
    public let addedAt: TimeInterval
    public let manifestType: String
    public let licenseType: String
    public let clearKeyHex: String

    public init(
        key: String,
        sourceId: String,
        name: String,
        url: String,
        logo: String,
        group: String,
        episodesUrl: String? = nil,
        referer: String = "",
        origin: String = "",
        userAgent: String = "",
        addedAt: TimeInterval,
        manifestType: String = "",
        licenseType: String = "",
        clearKeyHex: String = ""
    ) {
        self.key = key
        self.sourceId = sourceId
        self.name = name
        self.url = url
        self.logo = logo
        self.group = group
        self.episodesUrl = episodesUrl
        self.referer = referer
        self.origin = origin
        self.userAgent = userAgent
        self.addedAt = addedAt
        self.manifestType = manifestType
        self.licenseType = licenseType
        self.clearKeyHex = clearKeyHex
    }

    enum CodingKeys: String, CodingKey {
        case key, sourceId, name, url, logo, group, episodesUrl, referer, origin, userAgent, addedAt, manifestType, licenseType, clearKeyHex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        sourceId = try c.decode(String.self, forKey: .sourceId)
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        logo = try c.decodeIfPresent(String.self, forKey: .logo) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? "Khác"
        episodesUrl = try c.decodeIfPresent(String.self, forKey: .episodesUrl)
        referer = try c.decodeIfPresent(String.self, forKey: .referer) ?? ""
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        userAgent = try c.decodeIfPresent(String.self, forKey: .userAgent) ?? ""
        addedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .addedAt) ?? 0
        manifestType = try c.decodeIfPresent(String.self, forKey: .manifestType) ?? ""
        licenseType = try c.decodeIfPresent(String.self, forKey: .licenseType) ?? ""
        clearKeyHex = try c.decodeIfPresent(String.self, forKey: .clearKeyHex) ?? ""
    }

    public func toChannelItem() -> ChannelItem {
        ChannelItem(
            id: key,
            name: name,
            url: url,
            logo: logo,
            group: group,
            episodesUrl: episodesUrl,
            referer: referer,
            origin: origin,
            userAgent: userAgent,
            isInfoCard: false,
            manifestType: manifestType,
            licenseType: licenseType,
            clearKeyHex: clearKeyHex
        )
    }
}

public enum ServerMode: String, Codable, Sendable {
    case auto = "auto"
    case standby = "standby"
}

public struct StreamQualityOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let shortLabel: String
    public let minDimension: Int
    public let bandwidth: Int
    public let variantIndex: Int

    public static let auto = StreamQualityOption(
        id: "auto",
        label: "Tự động",
        shortLabel: "Auto",
        minDimension: 0,
        bandwidth: 0,
        variantIndex: -1
    )

    public init(id: String, label: String, shortLabel: String, minDimension: Int, bandwidth: Int, variantIndex: Int) {
        self.id = id
        self.label = label
        self.shortLabel = shortLabel
        self.minDimension = minDimension
        self.bandwidth = bandwidth
        self.variantIndex = variantIndex
    }
}

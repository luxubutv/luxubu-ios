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
    public let policyRevision: String?
    public let catalogRevision: String?
    public let accessStatus: String?
    public let reason: String?
    public let homeTitle: String?
    public let message: String?
    public let announcement: AnnouncementPayload?
    public let iosUpdate: IosUpdatePayload?
    public let tvosUpdate: IosUpdatePayload?
    public let branding: AppBrandingPayload?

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

    public init(
        ok: Bool? = true,
        enabled: Bool? = true,
        versionCode: Int? = nil,
        versionName: String? = nil,
        url: String? = nil,
        tipaUrl: String? = nil,
        sourceUrl: String? = nil,
        appPageUrl: String? = "https://tvluxubu.pages.dev/",
        sha256: String? = nil,
        releaseNotes: String? = nil,
        updateAvailable: Bool? = true
    ) {
        self.ok = ok
        self.enabled = enabled
        self.versionCode = versionCode
        self.versionName = versionName
        self.url = url
        self.tipaUrl = tipaUrl
        self.sourceUrl = sourceUrl
        self.appPageUrl = appPageUrl
        self.sha256 = sha256
        self.releaseNotes = releaseNotes
        self.updateAvailable = updateAvailable
    }
}

public struct SourceItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let url: String
    public let logo: String
    public let isCustom: Bool
    public let isFilm4k: Bool
    public let isMovie: Bool
    public let isSports: Bool
    public let isTivi: Bool
    public let isYoutube: Bool
    public let movieProvider: String
    public let searchUrl: String?

    public init(
        id: String,
        name: String,
        url: String,
        logo: String = "",
        isCustom: Bool = false,
        isFilm4k: Bool = false,
        isMovie: Bool = false,
        isSports: Bool = false,
        isTivi: Bool = false,
        isYoutube: Bool = false,
        movieProvider: String = "",
        searchUrl: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.logo = logo
        self.isCustom = isCustom
        self.isFilm4k = isFilm4k
        self.isMovie = isMovie
        self.isSports = isSports
        self.isTivi = isTivi
        self.isYoutube = isYoutube
        self.movieProvider = movieProvider
        self.searchUrl = searchUrl
    }

    enum CodingKeys: String, CodingKey {
        case id, name, url, logo, isCustom, isFilm4k, isMovie, isSports, isTivi, isYoutube, movieProvider, searchUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        logo = (try? c.decodeIfPresent(String.self, forKey: .logo)) ?? ""
        isCustom = (try? c.decodeIfPresent(Bool.self, forKey: .isCustom)) ?? false
        isFilm4k = (try? c.decodeIfPresent(Bool.self, forKey: .isFilm4k)) ?? false
        isMovie = (try? c.decodeIfPresent(Bool.self, forKey: .isMovie)) ?? false
        isSports = (try? c.decodeIfPresent(Bool.self, forKey: .isSports)) ?? false
        isTivi = (try? c.decodeIfPresent(Bool.self, forKey: .isTivi)) ?? false
        isYoutube = (try? c.decodeIfPresent(Bool.self, forKey: .isYoutube)) ?? false
        movieProvider = (try? c.decodeIfPresent(String.self, forKey: .movieProvider)) ?? ""
        searchUrl = try? c.decodeIfPresent(String.self, forKey: .searchUrl)
    }

    public var isHh3d: Bool {
        let lid = id.lowercased()
        let lu = url.lowercased()
        return lid == "movie-hh3d-test" || lu.contains("id=movie-hh3d-test")
    }

    public var isNguonc: Bool {
        let lid = id.lowercased()
        let lu = url.lowercased()
        return lid == "movie-nguonc-test" || lu.contains("id=movie-nguonc-test") || movieProvider.lowercased() == "nguonc"
    }

    public var isCpc: Bool {
        let lid = id.lowercased()
        let lu = url.lowercased()
        return lid == "movie-cpc-test" || lu.contains("id=movie-cpc-test") || movieProvider.lowercased() == "cpc"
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
    public let searchProvider: String
    public let searchSlug: String
    public let searchBadge: String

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
        clearKeyHex: String = "",
        searchProvider: String = "",
        searchSlug: String = "",
        searchBadge: String = ""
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
        self.searchProvider = searchProvider
        self.searchSlug = searchSlug
        self.searchBadge = searchBadge
    }

    enum CodingKeys: String, CodingKey {
        case id, name, url, logo, group, episodesUrl, referer, origin, userAgent, isInfoCard, manifestType, licenseType, clearKeyHex, searchProvider, searchSlug, searchBadge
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
        searchProvider = try c.decodeIfPresent(String.self, forKey: .searchProvider) ?? ""
        searchSlug = try c.decodeIfPresent(String.self, forKey: .searchSlug) ?? ""
        searchBadge = try c.decodeIfPresent(String.self, forKey: .searchBadge) ?? ""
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
        return u.contains("/hl?id=")
            || u.contains("xoilac-fullmatch")
            || u.contains("highlight")
            || u.contains("apisportpulse")
            || u.hasSuffix(".mp4")
            || u.contains(".mp4?")
            || OkruHighlightResolver.extractOkruId(from: url) != nil
    }
}

public struct CinemaProviderOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let shortLabel: String
    public let fullLabel: String

    public static let allOptions: [CinemaProviderOption] = [
        CinemaProviderOption(id: "all", shortLabel: "Cả 9 rạp", fullLabel: "Tìm cả 9 rạp"),
        CinemaProviderOption(id: "kk", shortLabel: "Rạp 1", fullLabel: "Rạp 1 (KKPhim)"),
        CinemaProviderOption(id: "mam", shortLabel: "Rạp 2", fullLabel: "Rạp 2 (Mầm Phim)"),
        CinemaProviderOption(id: "vs", shortLabel: "Rạp 3", fullLabel: "Rạp 3 (VSMOV)"),
        CinemaProviderOption(id: "hihi", shortLabel: "Rạp 4", fullLabel: "Rạp 4 (HiHiPhim)"),
        CinemaProviderOption(id: "np", shortLabel: "Rạp 5", fullLabel: "Rạp 5"),
        CinemaProviderOption(id: "cobe", shortLabel: "Rạp 6", fullLabel: "Rạp 6 (Cô Bé Phim)"),
        CinemaProviderOption(id: "film4k", shortLabel: "Rạp 7", fullLabel: "Rạp 7 (Film4k)"),
        CinemaProviderOption(id: "nguonc", shortLabel: "Rạp 8", fullLabel: "Rạp 8"),
        CinemaProviderOption(id: "cpc", shortLabel: "Rạp 9", fullLabel: "Rạp 9 (Phim 3D CPC)")
    ]

    public static func shortName(for provider: String) -> String {
        switch provider.lowercased() {
        case "kk": return "Rạp 1"
        case "mam": return "Rạp 2"
        case "vs", "vsmov": return "Rạp 3"
        case "hihi": return "Rạp 4"
        case "np", "nguonphim": return "Rạp 5"
        case "cobe": return "Rạp 6"
        case "film4k": return "Rạp 7"
        case "nguonc": return "Rạp 8"
        case "cpc": return "Rạp 9"
        case "hh3d": return "Hoạt Hình 3D"
        default: return "Rạp phim"
        }
    }
}

public struct CinemaSearchResponse: Sendable {
    public let items: [ChannelItem]
    public let hasMore: Bool
    public let failedProviders: [String]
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

public struct SeriesResumeRecord: Codable, Sendable {
    public let movieKey: String
    public let episodeIndex: Int
    public let episodeUrl: String
    public let episodeName: String
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let updatedAt: TimeInterval
}

public struct Hh3dSiteInfo: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let origin: String
    public let listPath: String

    public init(id: String, name: String, origin: String, listPath: String) {
        self.id = id
        self.name = name
        self.origin = origin
        self.listPath = listPath
    }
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
    public let searchProvider: String
    public let searchSlug: String
    public let searchBadge: String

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
        clearKeyHex: String = "",
        searchProvider: String = "",
        searchSlug: String = "",
        searchBadge: String = ""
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
        self.searchProvider = searchProvider
        self.searchSlug = searchSlug
        self.searchBadge = searchBadge
    }

    enum CodingKeys: String, CodingKey {
        case key, sourceId, name, url, logo, group, episodesUrl, referer, origin, userAgent, addedAt, manifestType, licenseType, clearKeyHex, searchProvider, searchSlug, searchBadge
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
        searchProvider = try c.decodeIfPresent(String.self, forKey: .searchProvider) ?? ""
        searchSlug = try c.decodeIfPresent(String.self, forKey: .searchSlug) ?? ""
        searchBadge = try c.decodeIfPresent(String.self, forKey: .searchBadge) ?? ""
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
            clearKeyHex: clearKeyHex,
            searchProvider: searchProvider,
            searchSlug: searchSlug,
            searchBadge: searchBadge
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

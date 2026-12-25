import Foundation
import SwiftUI
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Dynamic R2 App Branding Cache & Sync Manager (iOS + tvOS)

public struct AppBrandingPayload: Codable, Equatable, Sendable {
    public let rev: String
    public let logoUrl: String
    public let defaultIconUrl: String
    public let backgroundUrl: String
    public let backgroundDim: Int
    public let sourceIcons: [String: String]

    public static let empty = AppBrandingPayload(
        rev: "",
        logoUrl: "",
        defaultIconUrl: "",
        backgroundUrl: "",
        backgroundDim: 35,
        sourceIcons: [:]
    )

    public init(
        rev: String = "",
        logoUrl: String = "",
        defaultIconUrl: String = "",
        backgroundUrl: String = "",
        backgroundDim: Int = 35,
        sourceIcons: [String: String] = [:]
    ) {
        self.rev = rev.trimmingCharacters(in: .whitespacesAndNewlines)
        self.logoUrl = Self.cleanUrl(logoUrl)
        self.defaultIconUrl = Self.cleanUrl(defaultIconUrl)
        self.backgroundUrl = Self.cleanUrl(backgroundUrl)
        self.backgroundDim = Self.clampDim(backgroundDim)
        var cleanIcons: [String: String] = [:]
        for (k, v) in sourceIcons {
            let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = Self.cleanUrl(v)
            if !key.isEmpty && !url.isEmpty {
                cleanIcons[key] = url
            }
        }
        self.sourceIcons = cleanIcons
    }

    enum CodingKeys: String, CodingKey {
        case rev, logoUrl, defaultIconUrl, backgroundUrl, backgroundDim, sourceIcons
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let r = (try? c.decodeIfPresent(String.self, forKey: .rev)) ?? ""
        let logo = (try? c.decodeIfPresent(String.self, forKey: .logoUrl)) ?? ""
        let defIcon = (try? c.decodeIfPresent(String.self, forKey: .defaultIconUrl)) ?? ""
        let bg = (try? c.decodeIfPresent(String.self, forKey: .backgroundUrl)) ?? ""
        let dim = (try? c.decodeIfPresent(Int.self, forKey: .backgroundDim))
            ?? Int((try? c.decodeIfPresent(Double.self, forKey: .backgroundDim)) ?? 35)
        let icons = (try? c.decodeIfPresent([String: String].self, forKey: .sourceIcons)) ?? [:]
        self.init(
            rev: r,
            logoUrl: logo,
            defaultIconUrl: defIcon,
            backgroundUrl: bg,
            backgroundDim: dim,
            sourceIcons: icons
        )
    }

    public static func fromDictionary(_ obj: [String: Any]) -> AppBrandingPayload {
        let r = (obj["rev"] as? String) ?? ""
        let logo = (obj["logoUrl"] as? String) ?? ""
        let defIcon = (obj["defaultIconUrl"] as? String) ?? ""
        let bg = (obj["backgroundUrl"] as? String) ?? ""
        let dim: Int
        if let i = obj["backgroundDim"] as? Int {
            dim = i
        } else if let n = obj["backgroundDim"] as? NSNumber {
            dim = n.intValue
        } else {
            dim = 35
        }
        var icons: [String: String] = [:]
        if let rawIcons = obj["sourceIcons"] as? [String: Any] {
            for (k, v) in rawIcons {
                if let s = v as? String, !s.isEmpty {
                    icons[k] = s
                }
            }
        }
        return AppBrandingPayload(
            rev: r,
            logoUrl: logo,
            defaultIconUrl: defIcon,
            backgroundUrl: bg,
            backgroundDim: dim,
            sourceIcons: icons
        )
    }

    public static func clampDim(_ raw: Int) -> Int {
        max(0, min(85, raw))
    }

    public static func isAllowedBrandingUrl(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 1024, let u = URL(string: s) else { return false }
        guard u.scheme?.lowercased() == "https", u.user == nil, u.password == nil else { return false }
        guard let host = u.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "0.0.0.0" || host == "::1"
            || host.hasSuffix(".local") || host.hasSuffix(".internal")
            || host.hasPrefix("10.") || host.hasPrefix("192.168.") {
            return false
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return false
            }
        }
        return true
    }

    public static func cleanUrl(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isAllowedBrandingUrl(s) ? s : ""
    }

    public var isDefaultEmpty: Bool {
        logoUrl.isEmpty && defaultIconUrl.isEmpty && backgroundUrl.isEmpty && sourceIcons.isEmpty
    }

    public var signature: String {
        let sortedIcons = sourceIcons.keys.sorted().map { "\($0)=\(sourceIcons[$0] ?? "")" }.joined(separator: "&")
        return "\(rev)|\(logoUrl)|\(defaultIconUrl)|\(backgroundUrl)|\(backgroundDim)|\(sortedIcons)"
    }
}

private struct PersistedBrandingMeta: Codable {
    var payload: AppBrandingPayload
    var urlToFile: [String: String]
    var syncedAt: TimeInterval
}

@MainActor
public final class BrandingManager: ObservableObject {
    public static let shared = BrandingManager()

    @Published public private(set) var config: AppBrandingPayload = .empty
    @Published public private(set) var logoImage: UIImage? = nil
    @Published public private(set) var defaultIconImage: UIImage? = nil
    @Published public private(set) var backgroundImage: UIImage? = nil
    @Published public private(set) var sourceIconImages: [String: UIImage] = [:]
    @Published public private(set) var hasServerSync: Bool = false

    public var backgroundDim: Int { config.backgroundDim }
    public var hasCustomBackground: Bool { backgroundImage != nil }

    private let cacheDir: URL
    private let filesDir: URL
    private let metaFile: URL
    private var urlToFile: [String: String] = [:]
    private var lastSyncedSignature: String = ""
    private var inFlightTask: Task<Void, Never>? = nil

    private nonisolated static let maxAssetBytes = 4 * 1024 * 1024 // 4 MB safety guard

    private init() {
        let fm = FileManager.default
        #if os(tvOS)
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        #else
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        #endif
        self.cacheDir = base.appendingPathComponent("LuXuBuBranding", isDirectory: true)
        self.filesDir = cacheDir.appendingPathComponent("files", isDirectory: true)
        self.metaFile = cacheDir.appendingPathComponent("branding_meta_v1.json")
        try? fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        loadFromDiskSync()
    }

    // MARK: - Instant Offline Disk Restore

    private func loadFromDiskSync() {
        guard let data = try? Data(contentsOf: metaFile),
              let meta = try? JSONDecoder().decode(PersistedBrandingMeta.self, from: data) else {
            return
        }
        self.config = meta.payload
        self.urlToFile = meta.urlToFile
        self.hasServerSync = true
        self.lastSyncedSignature = meta.payload.signature
        hydrateImagesFromDisk()
    }

    private func hydrateImagesFromDisk() {
        logoImage = loadImageForUrl(config.logoUrl)
        defaultIconImage = loadImageForUrl(config.defaultIconUrl)
        backgroundImage = loadImageForUrl(config.backgroundUrl)
        var nextIcons: [String: UIImage] = [:]
        for (srcId, urlStr) in config.sourceIcons {
            if let img = loadImageForUrl(urlStr) {
                nextIcons[srcId] = img
            }
        }
        sourceIconImages = nextIcons
    }

    private func loadImageForUrl(_ urlStr: String) -> UIImage? {
        guard !urlStr.isEmpty, let fileName = urlToFile[urlStr] else { return nil }
        let fileUrl = filesDir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: fileUrl), !data.isEmpty else { return nil }
        return UIImage(data: data)
    }

    private func allReferencedFilesExist(for payload: AppBrandingPayload) -> Bool {
        let urls = collectUrls(from: payload)
        let fm = FileManager.default
        for u in urls {
            guard let fn = urlToFile[u] else { return false }
            let path = filesDir.appendingPathComponent(fn).path
            if !fm.fileExists(atPath: path) { return false }
        }
        return true
    }

    private func collectUrls(from payload: AppBrandingPayload) -> Set<String> {
        var set = Set<String>()
        if !payload.logoUrl.isEmpty { set.insert(payload.logoUrl) }
        if !payload.defaultIconUrl.isEmpty { set.insert(payload.defaultIconUrl) }
        if !payload.backgroundUrl.isEmpty { set.insert(payload.backgroundUrl) }
        for v in payload.sourceIcons.values where !v.isEmpty {
            set.insert(v)
        }
        return set
    }

    // MARK: - Source Icon Lookup

    public func iconImage(for source: SourceItem) -> UIImage? {
        if let exact = sourceIconImages[source.id] {
            return exact
        }
        let lowerId = source.id.lowercased()
        if let ciMatch = sourceIconImages.first(where: { $0.key.lowercased() == lowerId })?.value {
            return ciMatch
        }
        if !hasServerSync, !source.logo.isEmpty, let cached = loadImageForUrl(source.logo) {
            return cached
        }
        return defaultIconImage
    }

    // MARK: - Revision-Gated Async Sync from Cloudflare R2

    public func syncFromServer(_ incoming: AppBrandingPayload) {
        hasServerSync = true
        let sig = incoming.signature
        let allCached = allReferencedFilesExist(for: incoming)

        // Update dim/config immediately if unchanged assets
        if sig == lastSyncedSignature && allCached {
            return
        }

        // Admin reset to default: clear immediately and prune disk cache
        if incoming.isDefaultEmpty {
            inFlightTask?.cancel()
            config = incoming
            urlToFile = [:]
            logoImage = nil
            defaultIconImage = nil
            backgroundImage = nil
            sourceIconImages = [:]
            lastSyncedSignature = sig
            persistMetaAndPrune(keepFiles: [])
            return
        }

        // Apply dim & already-cached assets immediately while fetching new/updated ones
        config = incoming
        hydrateImagesFromDisk()

        let existingMap = self.urlToFile
        let filesDirCopy = self.filesDir
        let allUrls = collectUrls(from: incoming)
        let missingUrls = allUrls.filter { urlStr in
            guard let fn = existingMap[urlStr] else { return true }
            return !FileManager.default.fileExists(atPath: filesDirCopy.appendingPathComponent(fn).path)
        }

        if missingUrls.isEmpty {
            lastSyncedSignature = sig
            let keep = Set(allUrls.compactMap { existingMap[$0] })
            persistMetaAndPrune(keepFiles: keep)
            return
        }

        inFlightTask?.cancel()
        inFlightTask = Task { [weak self] in
            let downloaded = await Self.downloadMissingAssets(urls: Array(missingUrls), filesDir: filesDirCopy)
            guard !Task.isCancelled, let self else { return }
            var mergedMap = self.urlToFile
            for (u, fn) in downloaded {
                mergedMap[u] = fn
            }
            // Keep only URLs belonging to current revision
            let currentUrls = self.collectUrls(from: self.config)
            var prunedMap: [String: String] = [:]
            for u in currentUrls {
                if let fn = mergedMap[u] {
                    prunedMap[u] = fn
                }
            }
            self.urlToFile = prunedMap
            self.hydrateImagesFromDisk()
            if self.allReferencedFilesExist(for: self.config) {
                self.lastSyncedSignature = self.config.signature
            }
            self.persistMetaAndPrune(keepFiles: Set(prunedMap.values))
        }
    }

    private func persistMetaAndPrune(keepFiles: Set<String>) {
        let meta = PersistedBrandingMeta(
            payload: config,
            urlToFile: urlToFile,
            syncedAt: Date().timeIntervalSince1970
        )
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: metaFile, options: .atomic)
        }
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(at: filesDir, includingPropertiesForKeys: nil) {
            for item in entries where !keepFiles.contains(item.lastPathComponent) {
                try? fm.removeItem(at: item)
            }
        }
    }

    private nonisolated static func downloadMissingAssets(urls: [String], filesDir: URL) async -> [String: String] {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 25
        cfg.httpMaximumConnectionsPerHost = 6
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        return await withTaskGroup(of: (String, String)?.self) { group in
            for urlStr in urls {
                guard AppBrandingPayload.isAllowedBrandingUrl(urlStr), let url = URL(string: urlStr) else { continue }
                group.addTask {
                    var req = URLRequest(url: url)
                    req.httpMethod = "GET"
                    req.setValue("image/png,image/webp,image/jpeg,*/*;q=0.8", forHTTPHeaderField: "Accept")
                    guard let (data, resp) = try? await session.data(for: req),
                          let http = resp as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode),
                          !data.isEmpty,
                          data.count <= maxAssetBytes,
                          let ext = detectImageExtension(data),
                          UIImage(data: data) != nil else {
                        return nil
                    }
                    let hash = SHA256.hash(data: Data(urlStr.utf8)).map { String(format: "%02x", $0) }.joined()
                    let fileName = "\(hash.prefix(16)).\(ext)"
                    let dest = filesDir.appendingPathComponent(fileName)
                    do {
                        try data.write(to: dest, options: .atomic)
                        return (urlStr, fileName)
                    } catch {
                        return nil
                    }
                }
            }
            var out: [String: String] = [:]
            for await item in group {
                if let (u, fn) = item {
                    out[u] = fn
                }
            }
            return out
        }
    }

    public nonisolated static func detectImageExtension(_ data: Data) -> String? {
        guard data.count >= 12 else { return nil }
        let b = [UInt8](data.prefix(12))
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47
            && b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A {
            return "png"
        }
        // JPEG: FF D8 FF
        if b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF {
            return "jpg"
        }
        // WebP: RIFF....WEBP
        if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
            && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
            return "webp"
        }
        // GIF: GIF87a / GIF89a
        if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38 {
            return "gif"
        }
        return nil
    }
}

// MARK: - Reusable SwiftUI Branded Views (iOS & tvOS)

/// Full-bleed centered aspect-fill R2 background with configurable dark dim overlay,
/// falling back cleanly to the built-in radial navy theme gradient when no custom background is set.
public struct BrandedBackgroundView: View {
    let isTv: Bool
    @ObservedObject private var branding = BrandingManager.shared

    public init(isTv: Bool) {
        self.isTv = isTv
    }

    private var bgDark: Color { Color(red: 11/255, green: 20/255, blue: 28/255) }
    private var bgGlow: Color { Color(red: 19/255, green: 52/255, blue: 78/255) }

    public var body: some View {
        ZStack {
            bgDark.ignoresSafeArea()
            RadialGradient(
                gradient: Gradient(colors: [bgGlow.opacity(isTv ? 0.70 : 0.65), bgDark]),
                center: .top,
                startRadius: isTv ? 40 : 20,
                endRadius: isTv ? 960 : 520
            )
            .ignoresSafeArea()

            if let bg = branding.backgroundImage {
                GeometryReader { geo in
                    Image(uiImage: bg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                        .clipped()
                }
                .ignoresSafeArea()

                Color.black
                    .opacity(Double(branding.backgroundDim) / 100.0)
                    .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
    }
}

/// Dynamic horizontal brand logo (transparent PNG from R2) with built-in LuXuBuLogo fallback.
public struct BrandedLogoView: View {
    let height: CGFloat
    @ObservedObject private var branding = BrandingManager.shared

    public init(height: CGFloat) {
        self.height = height
    }

    public var body: some View {
        Group {
            if let img = branding.logoImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
            } else {
                Image("LuXuBuLogo")
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(height: height)
    }
}

/// Per-source custom icon -> Default shared icon -> Built-in SF Symbol fallback.
public struct BrandedSourceIconView: View {
    let source: SourceItem
    let size: CGFloat
    let cornerRadius: CGFloat
    let fallbackSymbol: String
    let fallbackSymbolSize: CGFloat
    let accentColor: Color
    @ObservedObject private var branding = BrandingManager.shared

    public init(
        source: SourceItem,
        size: CGFloat,
        cornerRadius: CGFloat,
        fallbackSymbol: String,
        fallbackSymbolSize: CGFloat,
        accentColor: Color
    ) {
        self.source = source
        self.size = size
        self.cornerRadius = cornerRadius
        self.fallbackSymbol = fallbackSymbol
        self.fallbackSymbolSize = fallbackSymbolSize
        self.accentColor = accentColor
    }

    public var body: some View {
        if let customImg = branding.iconImage(for: source) {
            Image(uiImage: customImg)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.15))
                    .frame(width: size, height: size)
                Image(systemName: fallbackSymbol)
                    .font(.system(size: fallbackSymbolSize, weight: .semibold))
                    .foregroundColor(accentColor)
            }
        }
    }
}

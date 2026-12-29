import Foundation

/// Page background choice mirroring upstream `AppBackground.kt`.
/// Photo IDs must strictly match canonical lowercase UUID format.
public enum PageBackgroundChoice: Equatable, Hashable, Sendable {
    case solid
    case mist
    case slate
    case photo(id: String)

    private static let uuidPattern: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: #"\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z"#
        )
    }()

    public var key: String {
        switch self {
        case .solid: return "solid"
        case .mist: return "mist"
        case .slate: return "slate"
        case .photo(let id): return "photo:\(id)"
        }
    }

    public static func isValidPhotoID(_ id: String?) -> Bool {
        guard let id else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return uuidPattern.firstMatch(in: id, options: [], range: range) != nil
    }

    public static func parse(_ key: String?) -> PageBackgroundChoice {
        guard let key else { return .solid }
        switch key {
        case "mist":
            return .mist
        case "slate":
            return .slate
        default:
            guard key.hasPrefix("photo:") else { return .solid }
            let id = String(key.dropFirst("photo:".count))
            return isValidPhotoID(id) ? .photo(id: id) : .solid
        }
    }
}

public struct WallpaperGradientPair: Equatable, Sendable {
    public let start: HoyiColorHex
    public let end: HoyiColorHex

    public init(start: HoyiColorHex, end: HoyiColorHex) {
        self.start = start
        self.end = end
    }
}

/// Persisted wallpaper choice and strength config mirroring upstream `AppBackgroundConfig` & `PageBackdrop.kt`.
public struct PageBackgroundConfig: Equatable, Hashable, Sendable {
    public static let minStrength = 10
    public static let maxStrength = 32
    public static let defaultStrength = 20
    public static let photoScrimAlphaByte = 96
    public static let photoScrimAlpha: Double = 96.0 / 255.0

    public let choice: PageBackgroundChoice
    public let strength: Int

    public var maskLevel: Int { 100 - strength }
    public var effectiveOpacity: Double { Double(strength) / 100.0 }
    public var key: String { "\(choice.key)|\(strength)" }

    public init(
        choice: PageBackgroundChoice = .solid,
        strength: Int = PageBackgroundConfig.defaultStrength
    ) {
        if case .photo(let id) = choice, !PageBackgroundChoice.isValidPhotoID(id) {
            self.choice = .solid
        } else {
            self.choice = choice
        }
        self.strength = min(max(strength, Self.minStrength), Self.maxStrength)
    }

    public static func restore(_ encoded: String?) -> PageBackgroundConfig {
        guard let encoded else { return PageBackgroundConfig() }
        let parts = encoded.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let choice = PageBackgroundChoice.parse(String(parts[0]))
        let strength = parts.count > 1
            ? (Int(parts[1]).map { min(max($0, minStrength), maxStrength) } ?? defaultStrength)
            : defaultStrength
        return PageBackgroundConfig(choice: choice, strength: strength)
    }

    /// Exact upstream Mist / Slate gradient hex pairs from `PageBackdrop.kt`.
    public static func gradient(for choice: PageBackgroundChoice, dark: Bool) -> WallpaperGradientPair? {
        switch choice {
        case .mist:
            return dark
                ? WallpaperGradientPair(start: HoyiColorHex("#405E65"), end: HoyiColorHex("#182829"))
                : WallpaperGradientPair(start: HoyiColorHex("#B5C9CC"), end: HoyiColorHex("#F8FCFC"))
        case .slate:
            return dark
                ? WallpaperGradientPair(start: HoyiColorHex("#5A5E71"), end: HoyiColorHex("#221F2D"))
                : WallpaperGradientPair(start: HoyiColorHex("#C2C5D1"), end: HoyiColorHex("#F9F8FB"))
        case .solid, .photo:
            return nil
        }
    }
}

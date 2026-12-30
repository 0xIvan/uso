import AppKit
import Foundation

struct LimitBucket: Equatable {
    var usedPercent: Double
    var windowMinutes: Double?
    var resetAt: TimeInterval?

    var remainingPercent: Double {
        min(max(100.0 - usedPercent, 0.0), 100.0)
    }
}

struct BaseLimits: Equatable {
    var fiveHour: LimitBucket?
    var weekly: LimitBucket?

    var hasExhaustedLimit: Bool {
        [fiveHour, weekly]
            .compactMap { $0 }
            .contains { $0.remainingPercent <= 0 }
    }
}

struct AdditionalLimit: Equatable {
    var name: String
    var bucket: LimitBucket
}

struct UsagePace: Equatable {
    var usedPercent: Double
    var expectedUsedPercent: Double

    var differencePercent: Double {
        usedPercent - expectedUsedPercent
    }

    var isOverPace: Bool {
        differencePercent > 0.5
    }

    var isUnderPace: Bool {
        differencePercent < -0.5
    }
}

enum UsagePaceCalculator {
    static func calculate(bucket: LimitBucket, at date: Date = Date()) -> UsagePace? {
        guard let windowMinutes = bucket.windowMinutes,
              windowMinutes.isFinite,
              windowMinutes > 0,
              let resetDate = UsageFormatting.resetDate(bucket.resetAt),
              resetDate > date else {
            return nil
        }

        let windowDuration = windowMinutes * 60
        let windowStart = resetDate.addingTimeInterval(-windowDuration)
        guard date >= windowStart else {
            return nil
        }

        let elapsed = date.timeIntervalSince(windowStart)
        let expectedUsedPercent = min(max(elapsed / windowDuration * 100, 0), 100)
        let usedPercent = min(max(bucket.usedPercent, 0), 100)
        return UsagePace(
            usedPercent: usedPercent,
            expectedUsedPercent: expectedUsedPercent
        )
    }
}

enum MenuLimitFilter {
    static func visibleAdditionalLimits(_ limits: [AdditionalLimit]) -> [AdditionalLimit] {
        limits.filter { !isCodexSpark53($0.name) }
    }

    private static func isCodexSpark53(_ name: String) -> Bool {
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return normalized.contains("53")
            && normalized.contains("codex")
            && normalized.contains("spark")
    }
}

struct AvailableReset: Equatable {
    var expiresAt: Date?
    var id: String? = nil
}

struct UsageSnapshot: Equatable {
    var planType: String?
    var baseLimits: BaseLimits
    var additionalLimits: [AdditionalLimit]
    var updatedAt: Date
    var availableResetCount: Int?
    var availableResets: [AvailableReset]?
    var accountIdentifier: String? = nil

    var hasAnyData: Bool {
        baseLimits.fiveHour != nil || baseLimits.weekly != nil || !additionalLimits.isEmpty
            || availableResetCount ?? 0 > 0
    }
}

enum UsageIssue: Error, Equatable {
    case notSignedIn
    case signInExpired
    case rateLimited
    case noData
    case unavailable

    init(httpStatus: Int) {
        switch httpStatus {
        case 401: self = .signInExpired
        case 429: self = .rateLimited
        default: self = .unavailable
        }
    }

    func title(for provider: UsageRing) -> String {
        switch self {
        case .signInExpired:
            return "\(provider.title) sign-in expired — open \(provider.appName) to renew"
        case .rateLimited:
            return "\(provider.title) rate limited — retrying in 5 minutes"
        case .notSignedIn:
            return "Not signed in"
        case .noData:
            return "No usage data available"
        case .unavailable:
            return "Usage is temporarily unavailable"
        }
    }
}

struct UsageLoadResult {
    var snapshot: UsageSnapshot?
    var issue: UsageIssue?
}

struct UsagePresentation {
    var snapshot: UsageSnapshot?
    var issue: UsageIssue?
    var isRefreshing: Bool

    static let loading = UsagePresentation(snapshot: nil, issue: nil, isRefreshing: true)
    static let notLoaded = UsagePresentation(snapshot: nil, issue: nil, isRefreshing: false)

    var isNotLoaded: Bool { snapshot == nil && issue == nil && !isRefreshing }

    var hasSignIn: Bool {
        issue != .notSignedIn && (snapshot != nil || issue != nil)
    }
}

enum UsageSnapshotPolicy {
    static func resolve(result: UsageLoadResult) -> UsagePresentation {
        guard let snapshot = result.snapshot, snapshot.hasAnyData, result.issue == nil else {
            return UsagePresentation(snapshot: nil, issue: result.issue ?? .unavailable, isRefreshing: false)
        }
        return UsagePresentation(snapshot: snapshot, issue: nil, isRefreshing: false)
    }
}

enum RefreshTrigger {
    case scheduled, wake, menu, settingsChanged, resetUsed

    // Shorter than the refresh timer: a tick arriving slightly early must not skip a whole cycle.
    static let interval: TimeInterval = 300
    private static let throttle: TimeInterval = 240

    var retriesDeclinedKeychain: Bool { self == .menu }

    // Codex reloads on every tick; the others are throttled, and a rate limit is never retried early.
    func due(enabled: [UsageRing], presentations: [UsageRing: UsagePresentation],
             lastRefresh: [UsageRing: Date], now: Date) -> [UsageRing] {
        enabled.filter { provider in
            guard let presentation = presentations[provider], !presentation.isRefreshing else { return false }
            if presentation.isNotLoaded { return true }
            switch self {
            case .settingsChanged: return false
            case .resetUsed: return provider == .codex
            case .scheduled, .wake, .menu:
                return now.timeIntervalSince(lastRefresh[provider] ?? .distantPast) >= Self.throttle
                    || (presentation.issue != .rateLimited && (provider == .codex || self != .scheduled))
            }
        }
    }
}

enum LimitDurationMapper {
    private static let fiveHourMinutes = 300.0
    private static let weeklyMinutes = 10_080.0

    static func map(primary: LimitBucket?, secondary: LimitBucket?) -> BaseLimits {
        var limits = BaseLimits()
        for bucket in [primary, secondary].compactMap({ $0 }) {
            guard let windowMinutes = bucket.windowMinutes else {
                continue
            }
            if limits.fiveHour == nil, approximately(windowMinutes, fiveHourMinutes) {
                limits.fiveHour = bucket
            } else if limits.weekly == nil, approximately(windowMinutes, weeklyMinutes) {
                limits.weekly = bucket
            }
        }
        return limits
    }

    private static func approximately(_ value: Double, _ expected: Double) -> Bool {
        abs(value - expected) <= max(0.01, expected * 0.000_001)
    }
}

enum UsageFormatting {
    static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value.rounded())
    }

    static func dateTime(_ date: Date, includesDate: Bool) -> String {
        guard includesDate else { return DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short) }
        return localized(date, template: "dMMMjm")
    }

    static func dayOrTime(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? dateTime(date, includesDate: false) : localized(date, template: "dMMM")
    }

    static func countdown(to date: Date, from now: Date = Date()) -> String {
        let minutes = Int(max(date.timeIntervalSince(now), 0) / 60)
        let (days, hours) = (minutes / 1_440, minutes / 60 % 24)
        if days > 0 { return hours > 0 ? "in \(days)d \(hours)h" : "in \(days)d" }
        if hours > 0 { return minutes % 60 > 0 ? "in \(hours)h \(minutes % 60)m" : "in \(hours)h" }
        return minutes > 0 ? "in \(minutes)m" : "in under 1m"
    }

    static func pace(_ pace: UsagePace) -> String {
        if pace.isOverPace { return "\(percent(pace.differencePercent)) ahead of pace" }
        if pace.isUnderPace { return "\(percent(-pace.differencePercent)) behind pace" }
        return "On pace"
    }

    private static func localized(_ date: Date, template: String) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    static func updated(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = Calendar.current.isDateInToday(date) ? .none : .short
        return formatter.string(from: date)
    }

    static func resetDate(_ timestamp: TimeInterval?) -> Date? {
        guard var timestamp, timestamp.isFinite, timestamp > 0 else {
            return nil
        }
        if timestamp > 10_000_000_000 {
            timestamp /= 1_000.0
        }
        return Date(timeIntervalSince1970: timestamp)
    }
}

enum RingPalette {
    static func color(forRemaining remaining: Double) -> NSColor {
        if remaining <= 20 {
            return NSColor(calibratedRed: 0.88, green: 0.22, blue: 0.20, alpha: 0.96)
        }
        if remaining <= 50 {
            return NSColor(calibratedRed: 0.92, green: 0.61, blue: 0.16, alpha: 0.96)
        }
        return NSColor(calibratedRed: 0.17, green: 0.62, blue: 0.28, alpha: 0.96)
    }
}

enum UsagePaceBand: Equatable {
    case healthy
    case warning
    case critical
}

struct PaceThresholds: Equatable {
    static let range = 0...50
    static let standard = PaceThresholds(warning: 5, critical: 10)

    /// Percentage points ahead of pace above which usage turns yellow, then red.
    var warning: Int
    var critical: Int

    var warningDescription: String {
        warning < critical ? "\(warning)–\(critical)% ahead of pace" : "Off: red starts at the same point"
    }

    var criticalDescription: String { "More than \(critical)% ahead of pace" }

    func band(for pace: UsagePace) -> UsagePaceBand {
        if pace.isOverPace, pace.differencePercent > Double(critical) { return .critical }
        if pace.isOverPace, pace.differencePercent > Double(warning) { return .warning }
        return .healthy
    }
}

enum PacePalette {
    static func color(for bucket: LimitBucket, thresholds: PaceThresholds) -> NSColor {
        if bucket.remainingPercent <= 0 { return RingPalette.color(forRemaining: 0) }
        guard let pace = UsagePaceCalculator.calculate(bucket: bucket) else { return .secondaryLabelColor }
        return color(for: thresholds.band(for: pace))
    }

    static func color(for band: UsagePaceBand) -> NSColor {
        switch band {
        case .healthy:
            return InterfaceStyle.dynamicColor(light: NSColor(calibratedRed: 0.08, green: 0.49, blue: 0.20, alpha: 0.98),
                                               dark: RingPalette.color(forRemaining: 100))
        case .warning:
            return RingPalette.color(forRemaining: 50)
        case .critical:
            return RingPalette.color(forRemaining: 20)
        }
    }
    /// The band colors are tuned for bars and rings; small text needs more contrast.
    static func textColor(for band: UsagePaceBand) -> NSColor {
        switch band {
        case .healthy:
            return color(for: .healthy)
        case .warning:
            return InterfaceStyle.dynamicColor(light: NSColor(calibratedRed: 0.60, green: 0.36, blue: 0, alpha: 1), dark: color(for: .warning))
        case .critical:
            return InterfaceStyle.dynamicColor(light: NSColor(calibratedRed: 0.76, green: 0.14, blue: 0.12, alpha: 1),
                                               dark: NSColor(calibratedRed: 1, green: 0.45, blue: 0.41, alpha: 1))
        }
    }
}

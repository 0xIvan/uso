import Foundation

/// Cursor and Grok Bot draw on one Cursor account allowance, readable with either app's sign-in.
final class CursorAllowanceClient {
    private let cursor: CursorUsageClient
    private let grok: GrokUsageClient

    init(cursor: CursorUsageClient = CursorUsageClient(), grok: GrokUsageClient = GrokUsageClient()) {
        self.cursor = cursor
        self.grok = grok
    }

    func load(preferring preferred: UsageRing, retryingDeclinedKeychain: Bool = false) -> UsageLoadResult {
        let first = load(preferred, retryingDeclinedKeychain)
        guard let issue = first.issue, canFallBack(from: preferred, issue) else { return first }
        let second = load(preferred == .grok ? .cursor : .grok, retryingDeclinedKeychain)
        return second.issue == nil || issue == .notSignedIn ? second : first
    }

    private func canFallBack(from source: UsageRing, _ issue: UsageIssue) -> Bool {
        switch issue {
        case .notSignedIn, .signInExpired, .noData: return true
        // Grok Bot reports a declined Keychain prompt this way. A Cursor network error must not cause that prompt.
        case .unavailable: return source == .grok
        case .rateLimited: return false
        }
    }

    private func load(_ source: UsageRing, _ retryingDeclinedKeychain: Bool) -> UsageLoadResult {
        var result = source == .grok ? grok.load(retryingDeclinedKeychain: retryingDeclinedKeychain) : cursor.load()
        // The two apps report different windows, so reset alerts must not compare one with the other.
        if let account = result.snapshot?.accountIdentifier {
            result.snapshot?.accountIdentifier = "\(source.rawValue).\(account)"
        }
        return result
    }
}

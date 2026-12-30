import Foundation

final class ClaudeUsageClient {
    private let store: ClaudeCredentialStore

    private let transport: (URLRequest) -> HTTPResult

    private let renewSignIn: () -> Bool

    private let renewalLock = NSLock()

    private var lastRenewal = Date.distantPast

    init(store: ClaudeCredentialStore = ClaudeCredentialStore(),
         transport: @escaping (URLRequest) -> HTTPResult = HTTPTransport().send,
         renewSignIn: @escaping () -> Bool = ClaudeCodeSignIn.renew) {
        self.store = store
        self.transport = transport
        self.renewSignIn = renewSignIn
    }

    func load() -> UsageLoadResult {
        do {
            guard var credentials = try store.read() else {
                return UsageLoadResult(snapshot: nil, issue: .notSignedIn)
            }
            var response = credentials.isExpired ? nil : fetchUsage(token: credentials.accessToken)
            if response == nil || response?.status == 401, renewThroughClaudeCode(),
               let renewed = try store.read(), !renewed.isExpired {
                credentials = renewed
                response = fetchUsage(token: renewed.accessToken)
            }
            guard let response else { throw UsageIssue.signInExpired }
            guard let status = response.status else { throw UsageIssue.unavailable }
            guard (200..<300).contains(status), let data = response.data, var snapshot = Self.decode(data) else {
                throw UsageIssue(httpStatus: status)
            }
            snapshot.accountIdentifier = store.accountIdentifier(for: credentials)
            snapshot.planType = credentials.oauth["subscriptionType"] as? String
            return UsageLoadResult(snapshot: snapshot, issue: snapshot.hasAnyData ? nil : .noData)
        } catch {
            return UsageLoadResult(snapshot: nil, issue: error as? UsageIssue ?? .unavailable)
        }
    }

    private func renewThroughClaudeCode() -> Bool {
        renewalLock.lock()
        defer { renewalLock.unlock() }
        guard Date().timeIntervalSince(lastRenewal) > 15 * 60 else { return false }
        lastRenewal = Date()
        return renewSignIn()
    }

    private func fetchUsage(token: String) -> HTTPResult {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        return transport(request)
    }

    static func token(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        return token
    }

    static func decode(_ data: Data) -> UsageSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func bucket(_ key: String, minutes: Double) -> LimitBucket? {
            guard let value = object[key] as? [String: Any],
                  let used = value["utilization"] as? Double, used.isFinite, (0...100).contains(used) else { return nil }
            let reset = (value["resets_at"] as? String).flatMap(ISO8601.date(from:))
            return LimitBucket(usedPercent: used, windowMinutes: minutes, resetAt: reset?.timeIntervalSince1970)
        }
        let additional = object.keys.sorted().filter { $0.hasPrefix("seven_day_") }.compactMap { key -> AdditionalLimit? in
            guard let value = bucket(key, minutes: 10_080) else { return nil }
            return AdditionalLimit(name: key.replacingOccurrences(of: "seven_day_", with: "").replacingOccurrences(of: "_", with: " ").capitalized, bucket: value)
        }
        return UsageSnapshot(planType: nil,
            baseLimits: BaseLimits(fiveHour: bucket("five_hour", minutes: 300), weekly: bucket("seven_day", minutes: 10_080)),
            additionalLimits: additional, updatedAt: Date())
    }
}

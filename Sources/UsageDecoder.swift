import Foundation

enum UsageDecoder {
    struct Credentials {
        var accessToken: String
        var accountID: String?
    }

    private struct AuthPayload: Decodable {
        var tokens: AuthTokens?
    }

    private struct AuthTokens: Decodable {
        var access_token: String?
        var account_id: String?
    }

    private struct LivePayload: Decodable {
        var plan_type: String?
        var rate_limit: RatePayload?
        var additional_rate_limits: [AdditionalUsagePayload]?
        var rate_limit_reset_credits: ResetCreditsPayload?
    }

    private struct ResetCreditsPayload: Decodable {
        // Banked resets can be available before usage is low enough to redeem one.
        var available_count: Int?
        var credits: [ResetCreditPayload]?
    }

    private struct ResetCreditPayload: Decodable {
        var id: String?
        var reset_type: String
        var status: String
        var expires_at: String?
    }

    private struct AdditionalUsagePayload: Decodable {
        var limit_name: String?
        var metered_feature: String?
        var rate_limit: RatePayload?
    }

    private struct RatePayload: Decodable {
        var primary: BucketPayload?
        var secondary: BucketPayload?
        var primary_window: BucketPayload?
        var secondary_window: BucketPayload?

        var primaryBucket: LimitBucket? {
            (primary ?? primary_window)?.bucket
        }

        var secondaryBucket: LimitBucket? {
            (secondary ?? secondary_window)?.bucket
        }

        var firstBucket: LimitBucket? {
            primaryBucket ?? secondaryBucket
        }
    }

    private struct BucketPayload: Decodable {
        var used_percent: Double?
        var window_minutes: Double?
        var limit_window_seconds: Double?
        var reset_at: Double?

        var bucket: LimitBucket? {
            guard let usedPercent = used_percent else {
                return nil
            }
            let minutes = window_minutes ?? limit_window_seconds.map { $0 / 60.0 }
            return LimitBucket(usedPercent: usedPercent, windowMinutes: minutes, resetAt: reset_at)
        }
    }

    static func credentials(from data: Data) -> Credentials? {
        guard let payload = try? JSONDecoder().decode(AuthPayload.self, from: data),
              let token = payload.tokens?.access_token,
              !token.isEmpty else {
            return nil
        }
        let accountID = payload.tokens?.account_id.flatMap { $0.isEmpty ? nil : $0 }
        return Credentials(accessToken: token, accountID: accountID)
    }

    static func availableResets(from data: Data) -> [AvailableReset]? {
        guard let payload = try? JSONDecoder().decode(ResetCreditsPayload.self, from: data),
              let credits = payload.credits else {
            return nil
        }
        return credits.filter { $0.status == "available" && $0.reset_type == "codex_rate_limits" }
            .map { credit in
                AvailableReset(expiresAt: credit.expires_at.flatMap(ISO8601.date(from:)), id: credit.id)
            }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    static func liveSnapshot(from data: Data, observedAt: Date = Date()) -> UsageSnapshot? {
        guard let payload = try? JSONDecoder().decode(LivePayload.self, from: data) else {
            return nil
        }
        let primary = payload.rate_limit?.primaryBucket
        let secondary = payload.rate_limit?.secondaryBucket
        let additional = (payload.additional_rate_limits ?? []).compactMap { item -> AdditionalLimit? in
            guard let bucket = item.rate_limit?.firstBucket else {
                return nil
            }
            let name = item.limit_name ?? item.metered_feature ?? "Additional"
            return AdditionalLimit(name: name, bucket: bucket)
        }.sorted { left, right in
            left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }

        return UsageSnapshot(
            planType: payload.plan_type,
            baseLimits: LimitDurationMapper.map(primary: primary, secondary: secondary),
            additionalLimits: additional,
            updatedAt: observedAt,
            availableResetCount: payload.rate_limit_reset_credits?.available_count.flatMap { $0 >= 0 ? $0 : nil }
        )
    }

    static func resetOutcome(from data: Data) -> ResetOutcome {
        struct Payload: Decodable { var code: String }
        switch (try? JSONDecoder().decode(Payload.self, from: data))?.code {
        case "reset", "already_redeemed": return .used
        case "nothing_to_reset": return .nothingToReset
        case "no_credit": return .noCredit
        default: return .unconfirmed
        }
    }
}

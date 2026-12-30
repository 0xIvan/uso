import Foundation

enum ResetOutcome: Equatable {
    case used, nothingToReset, noCredit, unconfirmed
}

/// One confirmed request to use a reset. Retrying the same value cannot use a second reset.
struct ResetRedemption {
    let requestID = UUID().uuidString.lowercased()
    var creditID: String?
    var accountIdentifier: String?
}

final class UsageClient {
    private static let base = URL(string: "https://chatgpt.com/backend-api/wham/")!
    static let usageURL = base.appendingPathComponent("usage")
    static let resetCreditsURL = base.appendingPathComponent("rate-limit-reset-credits")
    static let consumeResetURL = resetCreditsURL.appendingPathComponent("consume")

    private let authPath: URL
    private let transport: (URLRequest) -> HTTPResult

    init(codexHome: URL, transport: @escaping (URLRequest) -> HTTPResult = HTTPTransport(timeout: 10).send) {
        authPath = codexHome.appendingPathComponent("auth.json")
        self.transport = transport
    }

    func load() -> UsageLoadResult {
        guard let credentials = readCredentials() else {
            return UsageLoadResult(snapshot: nil, issue: .notSignedIn)
        }
        let response = transport(Self.request(to: Self.usageURL, credentials: credentials))
        guard let status = response.status, (200..<300).contains(status), let data = response.data,
              var snapshot = UsageDecoder.liveSnapshot(from: data) else {
            return UsageLoadResult(snapshot: nil, issue: response.status.map(UsageIssue.init(httpStatus:)) ?? .unavailable)
        }
        snapshot.accountIdentifier = Self.accountIdentifier(for: credentials)
        // Expiry details have a separate endpoint; failure must not discard live usage.
        if snapshot.availableResetCount != 0 {
            let details = transport(Self.request(to: Self.resetCreditsURL, credentials: credentials))
            if let status = details.status, (200..<300).contains(status),
               let resets = details.data.flatMap(UsageDecoder.availableResets(from:)) {
                snapshot.availableResets = resets
                snapshot.availableResetCount = resets.count
            }
        }
        return UsageLoadResult(snapshot: snapshot, issue: snapshot.hasAnyData ? nil : .noData)
    }

    func redeem(_ redemption: ResetRedemption) -> ResetOutcome {
        // The sign-in can change between showing the reset and confirming it.
        guard let credentials = readCredentials(),
              Self.accountIdentifier(for: credentials) == redemption.accountIdentifier else { return .noCredit }
        let response = transport(Self.consumeRequest(redemption, credentials: credentials))
        guard let status = response.status, (200..<300).contains(status), let data = response.data else { return .unconfirmed }
        return UsageDecoder.resetOutcome(from: data)
    }

    private func readCredentials() -> UsageDecoder.Credentials? {
        (try? Data(contentsOf: authPath)).flatMap(UsageDecoder.credentials(from:))
    }

    private static func accountIdentifier(for credentials: UsageDecoder.Credentials) -> String {
        AccountIdentifier.hash(credentials.accountID ?? credentials.accessToken)
    }

    static func request(to url: URL, credentials: UsageDecoder.Credentials) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        // The bearer token can span accounts; select the same account as Codex.
        request.setValue(credentials.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        return request
    }

    static func consumeRequest(_ redemption: ResetRedemption, credentials: UsageDecoder.Credentials) -> URLRequest {
        var request = request(to: consumeResetURL, credentials: credentials)
        var body = ["redeem_request_id": redemption.requestID]
        body["credit_id"] = redemption.creditID
        request.httpMethod = "POST"
        request.httpBody = try? JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }
}

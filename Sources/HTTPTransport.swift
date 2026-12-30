import CryptoKit
import Foundation

typealias HTTPResult = (status: Int?, data: Data?)

/// Blocking requests for the provider worker queues, without a persistent cache or cookies.
final class HTTPTransport {
    private static let userAgent = "Uso/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")"
    private let session: URLSession
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 15, delegate: URLSessionDelegate? = nil) {
        self.timeout = timeout
        let configuration = URLSessionConfiguration.ephemeral
        // Requests made right after waking start before the network is back.
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func send(_ original: URLRequest) -> HTTPResult {
        var request = original
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        final class ResponseBox: @unchecked Sendable {
            var data: Data?
            var response: URLResponse?
        }
        let box = ResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, _ in
            box.data = data
            box.response = response
            semaphore.signal()
        }
        task.resume()
        guard semaphore.wait(timeout: .now() + timeout + 1) == .success else {
            task.cancel()
            return (nil, nil)
        }
        return ((box.response as? HTTPURLResponse)?.statusCode, box.data)
    }
}

enum AccountIdentifier {
    static func hash(_ identity: String) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum ISO8601 {
    static func date(from text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

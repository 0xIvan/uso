import CryptoKit
import Darwin
import Foundation

final class AntigravityUsageClient {
    struct Server: Equatable {
        var pid: pid_t
        var csrfToken: String
        var isIDE: Bool
    }

    private static let service = "/exa.language_server_pb.LanguageServerService/"
    private let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrust(), delegateQueue: nil)

    private let cliPath: String?

    init(cliPath: String? = AntigravityUsageClient.installedCLI()) {
        self.cliPath = cliPath
    }

    func load() -> UsageLoadResult {
        let servers = Self.runningServers()
        let local = servers.isEmpty ? nil : loadFromServers(servers)
        if let local, local.issue == nil { return local }
        guard let cliPath else { return local ?? UsageLoadResult(snapshot: nil, issue: .notSignedIn) }
        let cli = Self.loadFromCLI(path: cliPath)
        return cli.issue == .notSignedIn ? local ?? cli : cli
    }

    private func loadFromServers(_ servers: [Server]) -> UsageLoadResult {
        for server in servers {
            for port in Self.listeningPorts(of: server.pid) {
                let status = send("GetUserStatus", body: Self.metadataBody, port: port, token: server.csrfToken)
                guard let code = status.status, (200..<300).contains(code), let userStatus = status.data else { continue }
                let summary = send("RetrieveUserQuotaSummary", body: #"{"forceRefresh":true}"#, port: port, token: server.csrfToken)
                let summaryData = summary.status.map { (200..<300).contains($0) } == true ? summary.data : nil
                guard var snapshot = Self.decode(summary: summaryData, userStatus: userStatus) else { continue }
                snapshot.accountIdentifier = Self.email(in: userStatus).map {
                    SHA256.hash(data: Data($0.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
                }
                return UsageLoadResult(snapshot: snapshot, issue: snapshot.hasAnyData ? nil : .noData)
            }
        }
        return UsageLoadResult(snapshot: nil, issue: .unavailable)
    }

    private static let metadataBody = #"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","ideVersion":"unknown","locale":"en"}}"#

    private func send(_ method: String, body: String, port: Int, token: String) -> (status: Int?, data: Data?) {
        var request = URLRequest(url: URL(string: "https://127.0.0.1:\(port)\(Self.service)\(method)")!, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(token, forHTTPHeaderField: "X-Codeium-Csrf-Token")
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
        guard semaphore.wait(timeout: .now() + 6) == .success else {
            task.cancel()
            return (nil, nil)
        }
        return ((box.response as? HTTPURLResponse)?.statusCode, box.data)
    }

    // MARK: - Local language server discovery

    /// The Antigravity app and IDE each run a language server that answers on loopback once given its CSRF token.
    static func runningServers() -> [Server] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var servers: [Server] = []
        for pid in pids.prefix(max(Int(count), 0)) where pid > 0 {
            var name = [CChar](repeating: 0, count: 64)
            guard proc_name(pid, &name, UInt32(name.count)) > 0,
                  isLanguageServerName(String(cString: name)),
                  let process = processArguments(pid),
                  let server = server(pid: pid, arguments: process.arguments, environment: process.environment) else { continue }
            servers.append(server)
        }
        return servers.sorted { !$0.isIDE && $1.isIDE }
    }

    static func isLanguageServerName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("language_server") || lower.hasPrefix("language-server")
    }

    static func server(pid: pid_t, arguments: [String], environment: [String: String]) -> Server? {
        let command = arguments.joined(separator: " ").lowercased()
        guard command.contains("antigravity") || command.contains("/gemini.app/") else { return nil }
        var token: String?
        for (index, argument) in arguments.enumerated() {
            if argument == "--csrf_token", arguments.indices.contains(index + 1) {
                token = arguments[index + 1]
            } else if argument.hasPrefix("--csrf_token=") {
                token = String(argument.dropFirst("--csrf_token=".count))
            }
        }
        // Newer Antigravity launchers pass the token in the environment instead of argv.
        guard let csrfToken = token ?? environment["ANTIGRAVITY_SERVER_CSRF_TOKEN"], !csrfToken.isEmpty else { return nil }
        let isIDE = ["antigravity ide.app/", "antigravity-ide", "/extensions/antigravity/bin/"].contains { command.contains($0) }
        return Server(pid: pid, csrfToken: csrfToken, isIDE: isIDE)
    }

    private static func processArguments(_ pid: pid_t) -> (arguments: [String], environment: [String: String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var strings: [String] = []
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            strings.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        var environment: [String: String] = [:]
        for entry in strings.dropFirst(argc) {
            guard let separator = entry.firstIndex(of: "=") else { continue }
            environment[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
        }
        return (Array(strings.prefix(argc)), environment)
    }

    private static func listeningPorts(of pid: pid_t) -> [Int] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 16)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * MemoryLayout<proc_fdinfo>.stride))
        guard filled > 0 else { return [] }
        var ports = Set<Int>()
        for descriptor in descriptors.prefix(Int(filled) / MemoryLayout<proc_fdinfo>.stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, length) == length,
                  info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            ports.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))))
        }
        return ports.sorted()
    }

    // MARK: - Antigravity CLI

    static func installedCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/agy", "/usr/local/bin/agy", "\(home)/.local/bin/agy"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// `agy -p /usage` prints the quota summary without sending a prompt. It runs in its own process group in a
    /// private directory, cannot open a browser, and is stopped as soon as it asks for a sign-in.
    static func loadFromCLI(path: String) -> UsageLoadResult {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent("uso-agy-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: directory) }
        let bin = directory.appendingPathComponent("bin")
        let blocker = bin.appendingPathComponent("open")
        do {
            try fileManager.createDirectory(at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data("#!/bin/sh\nexit 1\n".utf8).write(to: blocker)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocker.path)
            try fileManager.createSymbolicLink(at: bin.appendingPathComponent("xdg-open"), withDestinationURL: blocker)
        } catch {
            return UsageLoadResult(snapshot: nil, issue: .unavailable)
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(bin.path):\(environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")"
        environment["BROWSER"] = blocker.path
        // The CLI ignores any value other than the literal "true".
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        guard let run = runProcessGroup(path, ["-p", "/usage", "--output-format", "json"], environment: environment,
                                        directory: directory.path, timeout: 60,
                                        stopWhen: { $0.contains("Authentication required") }) else {
            return UsageLoadResult(snapshot: nil, issue: .unavailable)
        }
        if run.stopped { return UsageLoadResult(snapshot: nil, issue: .notSignedIn) }
        let lines = String(decoding: run.output, as: UTF8.self).split(separator: "\n").reversed()
        guard let report = lines.lazy.compactMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }).first else {
            return UsageLoadResult(snapshot: nil, issue: .unavailable)
        }
        if (report["error"] as? String)?.localizedCaseInsensitiveContains("authentication") == true {
            return UsageLoadResult(snapshot: nil, issue: .notSignedIn)
        }
        guard (report["status"] as? String)?.uppercased() == "SUCCESS",
              let snapshot = decode(summary: try? JSONSerialization.data(withJSONObject: report), userStatus: nil) else {
            return UsageLoadResult(snapshot: nil, issue: .unavailable)
        }
        return UsageLoadResult(snapshot: snapshot, issue: snapshot.hasAnyData ? nil : .noData)
    }

    private static func runProcessGroup(_ path: String, _ arguments: [String], environment: [String: String], directory: String,
                                        timeout: TimeInterval, stopWhen: @escaping (String) -> Bool) -> (output: Data, stopped: Bool)? {
        var output: [Int32] = [0, 0]
        guard pipe(&output) == 0 else { return nil }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_adddup2(&actions, output[1], 2)
        posix_spawn_file_actions_addclose(&actions, output[0])
        posix_spawn_file_actions_addclose(&actions, output[1])
        posix_spawn_file_actions_addchdir_np(&actions, directory)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        close(output[1])
        guard spawned == 0 else {
            close(output[0])
            return nil
        }
        final class State: @unchecked Sendable {
            let lock = NSLock()
            var data = Data()
            var stopped = false
        }
        let state = State()
        let reader = DispatchSemaphore(value: 0)
        let handle = FileHandle(fileDescriptor: output[0], closeOnDealloc: true)
        DispatchQueue.global(qos: .utility).async {
            while case let chunk = handle.availableData, !chunk.isEmpty {
                state.lock.lock()
                if state.data.count < 1 << 20 { state.data.append(chunk) }
                let stop = !state.stopped && stopWhen(String(decoding: state.data, as: UTF8.self))
                if stop { state.stopped = true }
                state.lock.unlock()
                if stop { killpg(pid, SIGTERM) }
            }
            reader.signal()
        }
        if reader.wait(timeout: .now() + timeout) == .timedOut {
            killpg(pid, SIGKILL)
            reader.wait()
        }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        // Stop helpers the CLI left in its process group, such as MCP servers.
        killpg(pid, SIGTERM)
        state.lock.lock()
        defer { state.lock.unlock() }
        return (state.data, state.stopped)
    }

    // MARK: - Decoding

    static func decode(summary: Data?, userStatus: Data?) -> UsageSnapshot? {
        let status = userStatus.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { $0["userStatus"] as? [String: Any] }
        let summaryObject = summary.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { camelCased($0) as? [String: Any] }
        guard summaryObject != nil || status != nil else { return nil }
        var limits = summaryObject.flatMap(summaryLimits) ?? BaseLimits()
        if limits == BaseLimits(), let status {
            limits.fiveHour = modelQuotaLimit(status)
        }
        return UsageSnapshot(planType: status.flatMap(plan), baseLimits: limits,
                             additionalLimits: [], updatedAt: Date(), source: .live)
    }

    private struct Bucket {
        var remaining: Double
        var resetAt: TimeInterval?
        var cadence: Cadence
    }

    private enum Cadence { case session, weekly, other }

    private static func summaryLimits(_ object: [String: Any]) -> BaseLimits? {
        let payload = object["response"] as? [String: Any] ?? object["summary"] as? [String: Any]
            ?? (object["command"] as? [String: Any])?["data"] as? [String: Any] ?? object
        guard let groups = payload["groups"] as? [[String: Any]] else { return nil }
        let buckets: [Bucket] = groups.flatMap { $0["buckets"] as? [[String: Any]] ?? [] }.compactMap { bucket in
            guard bucket["disabled"] as? Bool != true, let fraction = remainingFraction(bucket) else { return nil }
            let labels = (bucket["window"] as? String).flatMap { $0.isEmpty ? nil : [$0] }
                ?? [bucket["bucketId"] ?? bucket["id"], bucket["displayName"] ?? bucket["name"]].compactMap { $0 as? String }
            return Bucket(remaining: fraction, resetAt: (bucket["resetTime"] as? String).flatMap(timestamp),
                          cadence: cadence(labels))
        }
        func mostConstrained(_ cadence: Cadence, minutes: Double) -> LimitBucket? {
            // On a tie, prefer a bucket with a reset time: an unused group reports none.
            buckets.filter { $0.cadence == cadence }.min {
                $0.remaining != $1.remaining ? $0.remaining < $1.remaining : $0.resetAt != nil && $1.resetAt == nil
            }.map {
                LimitBucket(usedPercent: min(max((1 - $0.remaining) * 100, 0), 100), windowMinutes: minutes, resetAt: $0.resetAt)
            }
        }
        return BaseLimits(fiveHour: mostConstrained(.session, minutes: 300), weekly: mostConstrained(.weekly, minutes: 10_080))
    }

    /// The CLI report uses snake_case keys; the language server uses camelCase.
    private static func camelCased(_ value: Any) -> Any {
        if let array = value as? [Any] { return array.map(camelCased) }
        guard let dictionary = value as? [String: Any] else { return value }
        return Dictionary(dictionary.map { key, value in
            let parts = key.split(separator: "_")
            let camel = (parts.first.map(String.init) ?? "") + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
            return (camel, camelCased(value))
        }, uniquingKeysWith: { first, _ in first })
    }

    private static func remainingFraction(_ bucket: [String: Any]) -> Double? {
        if let value = bucket["remainingFraction"] as? Double { return value }
        guard let remaining = bucket["remaining"] as? [String: Any] else { return nil }
        if let value = remaining["remainingFraction"] as? Double { return value }
        return remaining["case"] as? String == "remainingFraction" ? remaining["value"] as? Double : nil
    }

    private static func cadence(_ labels: [String]) -> Cadence {
        let sessionAliases = ["session", "5h", "5-hour", "five hour", "five-hour"]
        var found = Cadence.other
        for label in labels {
            var value = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "-")
            if value.hasSuffix(" limit") { value = String(value.dropLast(" limit".count)) }
            func matches(_ alias: String) -> Bool { value == alias || value.hasSuffix("-\(alias)") }
            if sessionAliases.contains(where: matches) { return .session }
            if matches("weekly") { found = .weekly }
        }
        return found
    }

    /// The IDE's language server reports only per-model session quotas, not the weekly summary.
    private static func modelQuotaLimit(_ status: [String: Any]) -> LimitBucket? {
        let configs = (status["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]] ?? []
        let quotas = configs.compactMap { $0["quotaInfo"] as? [String: Any] }
            .compactMap { quota in (quota["remainingFraction"] as? Double).map { ($0, quota["resetTime"] as? String) } }
        return quotas.min { $0.0 < $1.0 }.map {
            LimitBucket(usedPercent: min(max((1 - $0.0) * 100, 0), 100), windowMinutes: 300, resetAt: $0.1.flatMap(timestamp))
        }
    }

    /// Antigravity reports the Unix epoch as the reset time of a group that has not been used.
    private static func timestamp(_ value: String) -> TimeInterval? {
        let formatter = ISO8601DateFormatter()
        var seconds = formatter.date(from: value)?.timeIntervalSince1970
        if seconds == nil {
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            seconds = formatter.date(from: value)?.timeIntervalSince1970 ?? Double(value)
        }
        return seconds.flatMap { $0 > 0 ? $0 : nil }
    }

    private static func plan(_ status: [String: Any]) -> String? {
        let info = (status["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any] ?? [:]
        let tier = status["userTier"] as? [String: Any] ?? [:]
        return [info["planDisplayName"], info["displayName"], info["productName"], info["planName"], tier["name"]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private static func email(in userStatus: Data) -> String? {
        let object = try? JSONSerialization.jsonObject(with: userStatus) as? [String: Any]
        return ((object?["userStatus"] as? [String: Any])?["email"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Antigravity's language server uses a self-signed certificate; trust it only for loopback requests.
private final class LoopbackTrust: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == "127.0.0.1",
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

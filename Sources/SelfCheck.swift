import Foundation
import AppKit

enum SelfCheck {
    static func run() -> Bool {
        let checks: [(String, () -> Bool)] = [
            ("signed-out providers are hidden while unavailable sign-ins remain visible", checkProviderVisibility),
            ("Claude idle five-hour windows show their normal not-started state", checkClaudeIdleWindow),
            ("nested rings put weekly outside and five-hour inside", checkNestedRings),
            ("missing usage windows draw no ring while zero-use limits remain visible", checkMissingRings),
            ("exhausted providers show a red exclamation instead of rings", checkExhaustedRendering),
            ("Claude windows, ISO timestamps, null and malformed data", checkClaudeDecoding),
            ("Grok Bot weekly window, stored token formats and malformed data", checkGrokDecoding),
            ("Cursor monthly window, percent fallback and malformed data", checkCursorDecoding),
            ("Antigravity quota summary, CLI report, model-quota fallback and server discovery", checkAntigravityDecoding),
            ("ring selection persists and allows all rings off", checkRingSelection),
            ("refreshes load only turned-on providers and respect the throttle", checkRefreshSchedule),
            ("side-by-side ring dimensions and unavailable fallback", checkRingLayout),
            ("usage and reset requests select the signed-in account", checkAccountSelection),
            ("legacy credentials and invalid sign-ins", checkLegacyCredentials),
            ("weekly in primary only", checkWeeklyPrimaryOnly),
            ("five-hour in secondary only", checkFiveHourSecondaryOnly),
            ("swapped dual buckets", checkSwappedBuckets),
            ("floating duration tolerance", checkFloatingTolerance),
            ("unknown duration stays unknown", checkUnknownDuration),
            ("remaining percentage clamping", checkRemainingClamping),
            ("exhausted limit detection", checkExhaustedLimitDetection),
            ("live decoding variants and additional list", checkLiveDecoding),
            ("available resets distinguish banked, zero, and unknown", checkAvailableResets),
            ("reset expiry dates exclude history and sort soonest first", checkResetExpiries),
            ("using a reset sends one retry-safe request for the confirmed account", checkResetRedemption),
            ("reset timestamp seconds and milliseconds", checkResetTimestamps),
            ("generic usage pace calculation", checkUsagePaceCalculation),
            ("pace color thresholds", checkPaceColorThresholds),
            ("invalid usage pace window is unavailable", checkInvalidUsagePaceWindow),
            ("menu hides only Codex 5.3 Spark", checkMenuLimitFilter),
            ("menu semantic ring roles", checkSemanticRingRoles),
            ("failed fetches hide usage and distinguish Claude retry from expired login", checkFailedFetchPresentation),
            ("successful live snapshot replaces prior values", checkLiveSnapshotReplacement),
        ]

        var failures: [String] = []
        for (name, check) in checks {
            if check() {
                print("PASS  \(name)")
            } else {
                failures.append(name)
                fputs("FAIL  \(name)\n", stderr)
            }
        }
        if failures.isEmpty {
            print("Uso self-check passed (\(checks.count) checks)")
            return true
        }
        fputs("Uso self-check failed (\(failures.count)/\(checks.count))\n", stderr)
        return false
    }

    private static func checkProviderVisibility() -> Bool {
        let name = "uso-visibility-check-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else { return false }
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = RingSettings(defaults: defaults)
        let absent = UsagePresentation(snapshot: nil, issue: .notSignedIn, isRefreshing: false)
        let unavailable = UsagePresentation(snapshot: nil, issue: .unavailable, isRefreshing: false)
        let signedOutCache = UsagePresentation(snapshot: snapshot(usedPercent: 20), issue: .notSignedIn, isRefreshing: false)
        guard settings.visible([.codex: absent, .claude: absent, .cursor: absent]).isEmpty,
              settings.visible([.codex: .loading, .claude: .loading, .cursor: .loading]).isEmpty,
              settings.visible([.codex: signedOutCache, .claude: unavailable]) == [.claude],
              settings.visible([.codex: unavailable, .claude: absent, .cursor: unavailable]) == [.codex, .cursor] else { return false }
        settings.set(.claude, enabled: false)
        return settings.visible([.codex: absent, .claude: unavailable]).isEmpty
            && !absent.hasSignIn && unavailable.hasSignIn
    }

    private static func checkClaudeIdleWindow() -> Bool {
        _ = NSApplication.shared
        let absent = UsagePresentation(snapshot: nil, issue: .notSignedIn, isRefreshing: false)
        var idle = snapshot(usedPercent: 0)
        idle.baseLimits = BaseLimits(fiveHour: LimitBucket(usedPercent: 0, windowMinutes: 300, resetAt: nil))
        let controller = MenuContentViewController()
        _ = controller.view
        func labels(in view: NSView) -> [String] {
            (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap { labels(in: $0) }
        }
        controller.update([.codex: absent, .claude: UsagePresentation(snapshot: idle, issue: nil, isRefreshing: false), .grok: absent], enabled: UsageRing.allCases)
        let idleLabels = labels(in: controller.view)
        guard idleLabels.contains("Window not started"), !idleLabels.contains("Reset time unavailable"),
              !idleLabels.contains("Codex"), idleLabels.contains("Claude"),
              !idleLabels.contains("Live"), !idleLabels.contains("Unavailable") else { return false }
        idle.baseLimits.fiveHour?.usedPercent = 10
        controller.update([.codex: absent, .claude: UsagePresentation(snapshot: idle, issue: nil, isRefreshing: false), .grok: absent], enabled: UsageRing.allCases)
        guard labels(in: controller.view).contains("Reset time unavailable") else { return false }
        controller.update([.codex: absent, .claude: absent, .grok: absent], enabled: UsageRing.allCases)
        let absentLabels = labels(in: controller.view)
        return absentLabels.contains("Codex: run codex login")
            && absentLabels.contains("Claude: run claude auth login")
            && absentLabels.contains("Grok Bot: open Cursor or Grok Bot and sign in")
    }

    private static func checkNestedRings() -> Bool {
        let now = Date().timeIntervalSince1970
        let weekly = LimitBucket(usedPercent: 30, windowMinutes: 10_080, resetAt: now + 604_800 * 0.9)
        let fiveHour = LimitBucket(usedPercent: 10, windowMinutes: 300, resetAt: now + 18_000 * 0.5)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("uso-ring-check-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: path) }
        guard (try? RingRenderer.writePreview(limits: [BaseLimits(fiveHour: fiveHour, weekly: weekly)], to: path)) != nil,
              let data = try? Data(contentsOf: path), let bitmap = NSBitmapImageRep(data: data),
              let outer = bitmap.colorAt(x: 22, y: 5)?.usingColorSpace(.deviceRGB),
              let inner = bitmap.colorAt(x: 22, y: 13)?.usingColorSpace(.deviceRGB) else { return false }
        return outer.redComponent > outer.greenComponent && inner.greenComponent > inner.redComponent
    }

    private static func checkMissingRings() -> Bool {
        let weeklyData = Data(#"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":30,"limit_window_seconds":604800},"secondary_window":null}}"#.utf8)
        guard let weeklyOnly = UsageDecoder.liveSnapshot(from: weeklyData),
              weeklyOnly.baseLimits.weekly != nil,
              weeklyOnly.baseLimits.fiveHour == nil else { return false }
        let idle = LimitBucket(usedPercent: 0, windowMinutes: 300, resetAt: nil)
        let limits = [
            weeklyOnly.baseLimits,
            BaseLimits(fiveHour: idle),
            BaseLimits(),
        ]
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("uso-missing-ring-check-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: path) }
        guard (try? RingRenderer.writePreview(limits: limits, to: path)) != nil,
              let data = try? Data(contentsOf: path),
              let bitmap = NSBitmapImageRep(data: data) else { return false }
        for (index, visible) in [(true, false), (false, true), (false, false)].enumerated() {
            guard let outer = bitmap.colorAt(x: 22 + index * 48, y: 5),
                  let inner = bitmap.colorAt(x: 22 + index * 48, y: 13),
                  (outer.alphaComponent > 0) == visible.0,
                  (inner.alphaComponent > 0) == visible.1 else { return false }
        }
        return true
    }

    private static func checkExhaustedRendering() -> Bool {
        let available = LimitBucket(usedPercent: 99.9, windowMinutes: 300, resetAt: nil)
        let exhausted = LimitBucket(usedPercent: 100, windowMinutes: 10_080, resetAt: nil)
        let overLimit = LimitBucket(usedPercent: 120, windowMinutes: 10_080, resetAt: nil)
        let limits = [
            BaseLimits(fiveHour: available, weekly: exhausted),
            BaseLimits(weekly: exhausted),
            BaseLimits(weekly: overLimit),
            BaseLimits(fiveHour: exhausted),
            BaseLimits(fiveHour: available, weekly: available),
        ]
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("uso-exhausted-check-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: path) }
        guard (try? RingRenderer.writePreview(limits: limits, to: path)) != nil,
              let data = try? Data(contentsOf: path),
              let bitmap = NSBitmapImageRep(data: data) else { return false }
        for index in 0..<4 {
            let centerX = 22 + index * 48
            guard let stem = bitmap.colorAt(x: centerX, y: 16)?.usingColorSpace(.deviceRGB),
                  let dot = bitmap.colorAt(x: centerX, y: 31)?.usingColorSpace(.deviceRGB),
                  stem.alphaComponent > 0.9, dot.alphaComponent > 0.9,
                  stem.redComponent > stem.greenComponent * 2,
                  dot.redComponent > dot.greenComponent * 2,
                  bitmap.colorAt(x: centerX - 17, y: 22)?.alphaComponent == 0,
                  bitmap.colorAt(x: centerX - 9, y: 22)?.alphaComponent == 0 else { return false }
        }
        return bitmap.colorAt(x: 22 + 4 * 48, y: 16)?.alphaComponent == 0
            && (bitmap.colorAt(x: 5 + 4 * 48, y: 22)?.alphaComponent ?? 0) > 0
    }

    private static func checkClaudeDecoding() -> Bool {
        let data = Data(#"{"five_hour":{"utilization":25,"resets_at":"2026-09-30T12:00:00.123Z"},"seven_day":{"utilization":60,"resets_at":"2026-10-05T12:00:00Z"},"seven_day_sonnet":{"utilization":12},"seven_day_opus":null}"#.utf8)
        guard let snapshot = ClaudeUsageClient.decode(data) else { return false }
        let invalid = ClaudeUsageClient.decode(Data(#"{"five_hour":{"utilization":-1},"seven_day":null}"#.utf8))
        return snapshot.baseLimits.fiveHour?.usedPercent == 25
            && snapshot.baseLimits.fiveHour?.windowMinutes == 300
            && snapshot.baseLimits.fiveHour?.resetAt != nil
            && snapshot.baseLimits.weekly?.windowMinutes == 10_080
            && snapshot.baseLimits.weekly?.remainingPercent == 40
            && snapshot.additionalLimits.count == 1
            && invalid?.hasAnyData == false
            && ClaudeUsageClient.decode(Data("[]".utf8)) == nil
            && ClaudeUsageClient.token(from: Data(#"{"claudeAiOauth":{"accessToken":"fixture"}}"#.utf8)) == "fixture"
            && ClaudeUsageClient.token(from: Data(#"{"apiKey":"fixture"}"#.utf8)) == nil
    }

    private static func checkGrokDecoding() -> Bool {
        let usage = #"{"currentPeriodStart":"2026-11-01T00:00:00Z","nextResetTimestampUtc":"2026-11-08T00:00:00.000Z","usagePercent":37.5,"grokPlanLabel":"SuperGrok"}"#
        let weekly = GrokUsageClient.decode(Data(usage.utf8))?.baseLimits.weekly
        let pooled = GrokUsageClient.decode(Data(#"{"usagePercent":10,"usesPooledEnterpriseAllowance":true}"#.utf8))
        let scoped = GrokUsageClient.storedAccessToken(from: Data(#"{"cursor-accounts":"{\"active\":\"abc\",\"accounts\":{\"abc\":{\"cursor-access-token\":\"djEw\"}}}"}"#.utf8))
        let plaintext = GrokUsageClient.storedAccessToken(from: Data(#"{"cursor-access-token":"plaintext:v1:Zml4dHVyZQ=="}"#.utf8))
        return weekly?.remainingPercent == 62.5
            && weekly?.windowMinutes == 10_080
            && weekly?.resetAt == 1_794_096_000
            && GrokUsageClient.decode(Data(usage.utf8))?.planType == "SuperGrok"
            && pooled?.hasAnyData == false
            && GrokUsageClient.decode(Data("[]".utf8)) == nil
            && scoped?.value == "djEw" && scoped?.encrypted == true && scoped?.account == "abc"
            && plaintext?.value == "fixture" && plaintext?.encrypted == false
            && GrokUsageClient.storedAccessToken(from: Data("{}".utf8)) == nil
    }

    private static func checkCursorDecoding() -> Bool {
        let usage = #"{"billingCycleStart":"1793750400000","billingCycleEnd":"1796428800000","planUsage":{"includedSpend":1500,"limit":2000,"totalPercentUsed":90}}"#
        let monthly = CursorUsageClient.decode(Data(usage.utf8))?.baseLimits.weekly
        let percentOnly = CursorUsageClient.decode(Data(#"{"planUsage":{"totalPercentUsed":40}}"#.utf8))?.baseLimits.weekly
        let spendMissing = CursorUsageClient.decode(Data(#"{"planUsage":{"limit":2000,"totalPercentUsed":40}}"#.utf8))?.baseLimits.weekly
        let spendText = CursorUsageClient.decode(Data(#"{"planUsage":{"limit":"2000","includedSpend":"500"}}"#.utf8))?.baseLimits.weekly
        let weekly = LimitBucket(usedPercent: 0, windowMinutes: 10_080, resetAt: nil)
        return monthly?.remainingPercent == 25
            && monthly?.windowMinutes == 44_640
            && monthly?.resetAt == 1_796_428_800
            && monthly.map(BaseLimitRole.weekly.title(for:)) == "Monthly"
            && BaseLimitRole.weekly.title(for: weekly) == "Weekly"
            && percentOnly?.remainingPercent == 60
            && percentOnly?.windowMinutes == nil
            && spendMissing?.remainingPercent == 60
            && spendText?.remainingPercent == 75
            && CursorUsageClient.decode(Data("{}".utf8))?.hasAnyData == false
            && CursorUsageClient.decode(Data("[]".utf8)) == nil
    }

    private static func checkAntigravityDecoding() -> Bool {
        let summary = #"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","remaining":{"remainingFraction":0.75},"resetTime":"2026-12-07T15:00:00Z"},{"bucketId":"gemini-weekly","remaining":{"remainingFraction":0.9}}]},{"displayName":"Claude and GPT models","buckets":[{"bucketId":"claude-gpt-5h","remaining":{"case":"remainingFraction","value":0.4}},{"bucketId":"claude-gpt-weekly","window":"weekly","remainingFraction":0.6,"resetTime":"1796000000"},{"bucketId":"retired-weekly","disabled":true,"remainingFraction":0}]}]}}"#
        let status = #"{"userStatus":{"email":"a@example.com","planStatus":{"planInfo":{"planName":"Pro"}},"cascadeModelConfigData":{"clientModelConfigs":[{"label":"Gemini","quotaInfo":{"remainingFraction":0.8,"resetTime":"2026-12-07T15:00:00.5Z"}},{"label":"Claude","quotaInfo":{"remainingFraction":0.3}},{"label":"Lite","quotaInfo":{}}]}}}"#
        let report = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"display_name":"Gemini Models","buckets":[{"bucket_id":"gemini-weekly","remaining":{"remaining_fraction":0.25},"reset_time":"1796000000"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"1796000000"}]}]}}}"#
        let cli = AntigravityUsageClient.decode(summary: Data(report.utf8), userStatus: nil)?.baseLimits
        let grouped = AntigravityUsageClient.decode(summary: Data(summary.utf8), userStatus: Data(status.utf8))
        let fallback = AntigravityUsageClient.decode(summary: nil, userStatus: Data(status.utf8))
        let server = AntigravityUsageClient.server(pid: 1, arguments: ["/Applications/Antigravity.app/Contents/Resources/bin/language_server_macos_arm", "--app_data_dir", "antigravity"],
                                                   environment: ["ANTIGRAVITY_SERVER_CSRF_TOKEN": "env"])
        let ide = AntigravityUsageClient.server(pid: 2, arguments: ["/x/extensions/antigravity/bin/language_server_macos", "--csrf_token", "argv"], environment: [:])
        func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.001 } ?? false }
        let fiveHour = grouped?.baseLimits.fiveHour, weekly = grouped?.baseLimits.weekly
        return near(fiveHour?.usedPercent, 60) && fiveHour?.windowMinutes == 300 && fiveHour?.resetAt == nil
            && near(weekly?.usedPercent, 40) && weekly?.windowMinutes == 10_080 && weekly?.resetAt == 1_796_000_000
            && grouped?.planType == "Pro"
            && near(cli?.weekly?.usedPercent, 75) && cli?.weekly?.resetAt == 1_796_000_000 && cli?.fiveHour?.resetAt == 1_796_000_000
            && near(fallback?.baseLimits.fiveHour?.usedPercent, 70) && fallback?.baseLimits.weekly == nil
            && AntigravityUsageClient.decode(summary: Data("[]".utf8), userStatus: nil) == nil
            && AntigravityUsageClient.decode(summary: Data("{}".utf8), userStatus: nil)?.hasAnyData == false
            && server == AntigravityUsageClient.Server(pid: 1, csrfToken: "env", isIDE: false)
            && ide == AntigravityUsageClient.Server(pid: 2, csrfToken: "argv", isIDE: true)
            && AntigravityUsageClient.server(pid: 3, arguments: ["/Applications/Windsurf.app/language_server_macos", "--csrf_token", "x"], environment: [:]) == nil
            && AntigravityUsageClient.server(pid: 4, arguments: ["/Applications/Antigravity.app/language_server_macos"], environment: [:]) == nil
            && AntigravityUsageClient.isLanguageServerName("language_server_macos_arm") && !AntigravityUsageClient.isLanguageServerName("Antigravity")
    }

    private static func checkRingSelection() -> Bool {
        let name = "uso-self-check-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else { return false }
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = RingSettings(defaults: defaults)
        guard settings.enabled == [.codex, .claude, .cursor, .antigravity] else { return false }
        for ring in UsageRing.allCases { settings.set(ring, enabled: false) }
        guard RingSettings(defaults: defaults).enabled.isEmpty else { return false }
        defaults.removeObject(forKey: "enabledUsageProviders")
        defaults.removeObject(forKey: "knownUsageProviders")
        defaults.set(["codexWeekly", "claudeFiveHour"], forKey: "enabledUsageRings")
        guard settings.enabled == [.codex, .claude, .cursor, .antigravity] else { return false }
        for ring in UsageRing.allCases { settings.set(ring, enabled: false) }
        settings.set(.claude, enabled: true)
        settings.set(.codex, enabled: true)
        settings.set(.codex, enabled: true)
        guard RingSettings(defaults: defaults).enabled == [.codex, .claude] else { return false }
        defaults.removeObject(forKey: "knownUsageProviders")
        defaults.set(["claude"], forKey: "enabledUsageProviders")
        guard settings.enabled == [.claude, .cursor, .antigravity],
              RingSettings(defaults: defaults).enabled == [.claude, .cursor, .antigravity] else { return false }
        defaults.set(["claude", "grok"], forKey: "enabledUsageProviders")
        defaults.removeObject(forKey: "sharedAllowanceIcon")
        guard settings.sharedAllowanceIcon == .grok, settings.enabled == [.claude, .grok] else { return false }
        settings.set(.grok, enabled: false)
        guard settings.enabled == [.claude], settings.sharedAllowanceIcon == .grok else { return false }
        settings.sharedAllowanceIcon = .cursor
        guard settings.enabled == [.claude] else { return false }
        settings.set(.cursor, enabled: true)
        settings.sharedAllowanceIcon = .grok
        return RingSettings(defaults: defaults).enabled == [.claude, .grok]
    }

    private static func checkRefreshSchedule() -> Bool {
        let now = Date()
        let failed = UsagePresentation(snapshot: nil, issue: .unavailable, isRefreshing: false)
        let limited = UsagePresentation(snapshot: nil, issue: .rateLimited, isRefreshing: false)
        let presentations: [UsageRing: UsagePresentation] = [.codex: failed, .claude: limited, .grok: failed, .cursor: .notLoaded]
        let recent = Dictionary(uniqueKeysWithValues: UsageRing.allCases.map { ($0, now) })
        func due(_ trigger: RefreshTrigger, _ enabled: [UsageRing], lastRefresh: [UsageRing: Date] = recent) -> [UsageRing] {
            trigger.due(enabled: enabled, presentations: presentations, lastRefresh: lastRefresh, now: now)
        }
        return due(.scheduled, [.codex, .claude, .cursor]) == [.codex, .cursor]
            && due(.scheduled, [.claude, .grok], lastRefresh: [:]) == [.claude, .grok]
            && due(.menu, [.claude, .grok]) == [.grok]
            && due(.settingsChanged, UsageRing.allCases) == [.cursor]
            && due(.resetUsed, [.codex, .claude, .grok]) == [.codex]
            && due(.scheduled, [.claude, .grok], lastRefresh: [.claude: now - 299.9, .grok: now - 299.9]) == [.claude, .grok]
            && due(.wake, []).isEmpty
            && RefreshTrigger.menu.retriesDeclinedKeychain
            && !RefreshTrigger.wake.retriesDeclinedKeychain && !RefreshTrigger.scheduled.retriesDeclinedKeychain
    }

    private static func checkRingLayout() -> Bool {
        RingRenderer.statusImage(limits: []).size.width == 22
            && RingRenderer.statusImage(limits: [BaseLimits()]).size.width == 22
            && RingRenderer.statusImage(limits: [BaseLimits(), BaseLimits()]).size.width == 46
            && PacePalette.color(for: LimitBucket(usedPercent: 20, windowMinutes: nil, resetAt: nil), thresholds: .standard) == NSColor.secondaryLabelColor
    }

    private static func checkAccountSelection() -> Bool {
        let fixture = Data(#"{"tokens":{"access_token":"test-token","account_id":"selected-account"}}"#.utf8)
        guard let credentials = UsageDecoder.credentials(from: fixture),
              credentials.accountID == "selected-account" else {
            return false
        }
        return zip([UsageClient.usageURL, UsageClient.resetCreditsURL], ["usage", "rate-limit-reset-credits"]).allSatisfy { url, path in
            let request = UsageClient.request(to: url, credentials: credentials)
            return request.url?.absoluteString == "https://chatgpt.com/backend-api/wham/\(path)"
                && request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token"
                && request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "selected-account"
        }
    }

    private static func checkLegacyCredentials() -> Bool {
        let fixtures = [
            #"{"tokens":{"access_token":"test-token"}}"#,
            #"{"tokens":{"access_token":"test-token","account_id":""}}"#,
        ]
        let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        return fixtures.allSatisfy { fixture in
            guard let credentials = UsageDecoder.credentials(from: Data(fixture.utf8)) else {
                return false
            }
            let request = UsageClient.request(to: url, credentials: credentials)
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token"
                && request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == nil
        }
            && UsageDecoder.credentials(from: Data(#"{"tokens":{"access_token":""}}"#.utf8)) == nil
            && UsageDecoder.credentials(from: Data(#"{"tokens":{"account_id":"selected-account"}}"#.utf8)) == nil
            && UsageDecoder.credentials(from: Data(#"{}"#.utf8)) == nil
            && UsageDecoder.credentials(from: Data("invalid json".utf8)) == nil
    }

    private static func checkWeeklyPrimaryOnly() -> Bool {
        let weekly = LimitBucket(usedPercent: 12, windowMinutes: 10_080, resetAt: nil)
        let limits = LimitDurationMapper.map(primary: weekly, secondary: nil)
        return limits.weekly == weekly && limits.fiveHour == nil
    }

    private static func checkFiveHourSecondaryOnly() -> Bool {
        let fiveHour = LimitBucket(usedPercent: 23, windowMinutes: 300, resetAt: nil)
        let limits = LimitDurationMapper.map(primary: nil, secondary: fiveHour)
        return limits.fiveHour == fiveHour && limits.weekly == nil
    }

    private static func checkSwappedBuckets() -> Bool {
        let weekly = LimitBucket(usedPercent: 34, windowMinutes: 10_080, resetAt: nil)
        let fiveHour = LimitBucket(usedPercent: 45, windowMinutes: 300, resetAt: nil)
        let limits = LimitDurationMapper.map(primary: weekly, secondary: fiveHour)
        return limits.fiveHour == fiveHour && limits.weekly == weekly
    }

    private static func checkFloatingTolerance() -> Bool {
        let fiveHour = LimitBucket(usedPercent: 56, windowMinutes: 299.999_999, resetAt: nil)
        let weeklyFromSeconds = LimitBucket(usedPercent: 67, windowMinutes: 604_800.000_06 / 60, resetAt: nil)
        let limits = LimitDurationMapper.map(primary: fiveHour, secondary: weeklyFromSeconds)
        return limits.fiveHour == fiveHour && limits.weekly == weeklyFromSeconds
    }

    private static func checkUnknownDuration() -> Bool {
        let unknown = LimitBucket(usedPercent: 78, windowMinutes: 60, resetAt: nil)
        let missing = LimitBucket(usedPercent: 89, windowMinutes: nil, resetAt: nil)
        let limits = LimitDurationMapper.map(primary: unknown, secondary: missing)
        return limits.fiveHour == nil && limits.weekly == nil
    }

    private static func checkRemainingClamping() -> Bool {
        LimitBucket(usedPercent: -25, windowMinutes: nil, resetAt: nil).remainingPercent == 100
            && LimitBucket(usedPercent: 40, windowMinutes: nil, resetAt: nil).remainingPercent == 60
            && LimitBucket(usedPercent: 140, windowMinutes: nil, resetAt: nil).remainingPercent == 0
    }

    private static func checkExhaustedLimitDetection() -> Bool {
        let available = LimitBucket(usedPercent: 99.9, windowMinutes: 300, resetAt: nil)
        let exhausted = LimitBucket(usedPercent: 100, windowMinutes: 10_080, resetAt: nil)
        return !BaseLimits(fiveHour: available, weekly: nil).hasExhaustedLimit
            && BaseLimits(fiveHour: available, weekly: exhausted).hasExhaustedLimit
    }

    private static func checkLiveDecoding() -> Bool {
        let fixture = #"""
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {"used_percent": 31, "limit_window_seconds": 604800, "reset_at": 2000000000000},
            "secondary": {"used_percent": 41, "window_minutes": 300, "reset_at": 2000000000}
          },
          "additional_rate_limits": [
            {
              "limit_name": "GPT-5 Codex",
              "rate_limit": {"primary": {"used_percent": 51, "window_minutes": 1440, "reset_at": 2000000000}}
            }
          ]
        }
        """#.data(using: .utf8)!
        guard let snapshot = UsageDecoder.liveSnapshot(from: fixture) else {
            return false
        }
        return snapshot.planType == "plus"
            && snapshot.baseLimits.fiveHour?.usedPercent == 41
            && snapshot.baseLimits.weekly?.usedPercent == 31
            && snapshot.additionalLimits == [
                AdditionalLimit(
                    name: "GPT-5 Codex",
                    bucket: LimitBucket(usedPercent: 51, windowMinutes: 1_440, resetAt: 2_000_000_000)
                )
            ]
    }

    private static func checkAvailableResets() -> Bool {
        let banked = #"{"rate_limit_reset_credits":{"available_count":2,"applicable_available_count":0}}"#.data(using: .utf8)!
        let zero = #"{"rate_limit_reset_credits":{"available_count":0}}"#.data(using: .utf8)!
        let missing = #"{}"#.data(using: .utf8)!
        let negative = #"{"rate_limit_reset_credits":{"available_count":-1}}"#.data(using: .utf8)!
        return UsageDecoder.liveSnapshot(from: banked)?.availableResetCount == 2
            && UsageDecoder.liveSnapshot(from: banked)?.hasAnyData == true
            && UsageDecoder.liveSnapshot(from: zero)?.availableResetCount == 0
            && UsageDecoder.liveSnapshot(from: zero)?.hasAnyData == false
            && UsageDecoder.liveSnapshot(from: missing)?.availableResetCount == nil
            && UsageDecoder.liveSnapshot(from: negative)?.availableResetCount == nil
    }

    private static func checkResetTimestamps() -> Bool {
        let seconds = 2_000_000_000.0
        let milliseconds = seconds * 1_000
        return UsageFormatting.resetDate(seconds) == UsageFormatting.resetDate(milliseconds)
    }

    private static func checkResetExpiries() -> Bool {
        let fixture = #"""
        {"credits": [
          {"reset_type":"codex_rate_limits","status":"available","expires_at":"2026-10-05T04:20:27Z"},
          {"reset_type":"codex_rate_limits","status":"redeemed","expires_at":"2026-10-01T00:00:00Z"},
          {"reset_type":"codex_rate_limits","status":"expired","expires_at":"2026-09-01T00:00:00Z"},
          {"reset_type":"other","status":"available","expires_at":"2026-10-01T00:00:00Z"},
          {"reset_type":"codex_rate_limits","status":"available","expires_at":"2026-10-04T02:35:12.257189Z"},
          {"reset_type":"codex_rate_limits","status":"available","expires_at":null}
        ]}
        """#.data(using: .utf8)!
        guard let resets = UsageDecoder.availableResets(from: fixture), resets.count == 3,
              let first = resets[0].expiresAt,
              let second = resets[1].expiresAt else {
            return false
        }
        return first < second
            && ISO8601DateFormatter().string(from: first) == "2026-10-04T02:35:12Z"
            && ISO8601DateFormatter().string(from: second) == "2026-10-05T04:20:27Z"
            && resets[2].expiresAt == nil
            && UsageDecoder.availableResets(from: Data(#"{"credits":[]}"#.utf8)) == []
            && UsageDecoder.availableResets(from: Data(#"{}"#.utf8)) == nil
    }

    private static func checkUsagePaceCalculation() -> Bool {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let weeklyReset = now.addingTimeInterval(6 * 24 * 60 * 60).timeIntervalSince1970
        let fiveHourReset = now.addingTimeInterval(4 * 60 * 60).timeIntervalSince1970
        let weekly = LimitBucket(usedPercent: 20, windowMinutes: 10_080, resetAt: weeklyReset)
        let fiveHour = LimitBucket(usedPercent: 10, windowMinutes: 300, resetAt: fiveHourReset)

        guard let weeklyPace = UsagePaceCalculator.calculate(bucket: weekly, at: now),
              let fiveHourPace = UsagePaceCalculator.calculate(bucket: fiveHour, at: now) else {
            return false
        }

        return abs(weeklyPace.expectedUsedPercent - (100.0 / 7.0)) < 0.001
            && abs(weeklyPace.differencePercent - (20.0 - 100.0 / 7.0)) < 0.001
            && weeklyPace.isOverPace
            && abs(fiveHourPace.expectedUsedPercent - 20) < 0.001
            && abs(fiveHourPace.differencePercent + 10) < 0.001
            && fiveHourPace.isUnderPace
    }

    private static func checkInvalidUsagePaceWindow() -> Bool {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let expired = LimitBucket(
            usedPercent: 20,
            windowMinutes: 300,
            resetAt: now.addingTimeInterval(-1).timeIntervalSince1970
        )
        let missingReset = LimitBucket(usedPercent: 20, windowMinutes: 300, resetAt: nil)
        return UsagePaceCalculator.calculate(bucket: expired, at: now) == nil
            && UsagePaceCalculator.calculate(bucket: missingReset, at: now) == nil
    }

    private static func checkPaceColorThresholds() -> Bool {
        let name = "uso-threshold-check-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else { return false }
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = RingSettings(defaults: defaults)
        func bands(_ thresholds: PaceThresholds) -> [UsagePaceBand] {
            [20, 30.5, 31, 35, 40, 40.1].map { thresholds.band(for: UsagePace(usedPercent: $0, expectedUsedPercent: 30)) }
        }
        guard bands(settings.paceThresholds) == [.healthy, .healthy, .healthy, .healthy, .warning, .critical] else { return false }
        settings.paceThresholds = PaceThresholds(warning: 2, critical: 5)
        guard bands(RingSettings(defaults: defaults).paceThresholds) == [.healthy, .healthy, .healthy, .warning, .critical, .critical] else { return false }
        settings.paceThresholds = PaceThresholds(warning: 0, critical: 0)
        return bands(settings.paceThresholds) == [.healthy, .healthy, .critical, .critical, .critical, .critical]
    }

    /// Using a reset spends something the user cannot get back, so its request and account guard are pinned here.
    private static func checkResetRedemption() -> Bool {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("uso-reset-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        guard (try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)) != nil,
              (try? Data(#"{"tokens":{"access_token":"test-token","account_id":"selected-account"}}"#.utf8)
                .write(to: home.appendingPathComponent("auth.json"))) != nil else { return false }
        var requests: [URLRequest] = []
        var reply: HTTPResult = (200, Data(#"{"code":"reset","windows_reset":2}"#.utf8))
        let client = UsageClient(codexHome: home) { requests.append($0); return reply }
        let redemption = ResetRedemption(creditID: "credit-1", accountIdentifier: AccountIdentifier.hash("selected-account"))
        guard client.redeem(ResetRedemption(creditID: "credit-1", accountIdentifier: AccountIdentifier.hash("other"))) == .noCredit,
              requests.isEmpty, client.redeem(redemption) == .used else { return false }
        for (response, outcome) in [
            ((200, Data(#"{"code":"already_redeemed"}"#.utf8)), ResetOutcome.used),
            ((200, Data(#"{"code":"nothing_to_reset"}"#.utf8)), .nothingToReset),
            ((200, Data(#"{"code":"no_credit"}"#.utf8)), .noCredit),
            ((200, Data(#"{"code":"new_code"}"#.utf8)), .unconfirmed),
            ((500, Data()), .unconfirmed),
            ((nil, nil), .unconfirmed),
        ] as [(HTTPResult, ResetOutcome)] {
            reply = response
            guard client.redeem(redemption) == outcome else { return false }
        }
        return requests.allSatisfy { request in
            let body = request.httpBody.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
            return request.httpMethod == "POST"
                && request.url?.absoluteString == "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume"
                && request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "selected-account"
                && body == ["redeem_request_id": redemption.requestID, "credit_id": "credit-1"]
        }
    }

    private static func checkMenuLimitFilter() -> Bool {
        let bucket = LimitBucket(usedPercent: 20, windowMinutes: 300, resetAt: nil)
        let limits = [
            AdditionalLimit(name: "GPT-5.3-Codex-Spark", bucket: bucket),
            AdditionalLimit(name: "Review model", bucket: bucket),
        ]
        return MenuLimitFilter.visibleAdditionalLimits(limits) == [limits[1]]
    }

    private static func checkSemanticRingRoles() -> Bool {
        var codex = snapshot(usedPercent: 25)
        codex.baseLimits.fiveHour = LimitBucket(usedPercent: 10, windowMinutes: 300, resetAt: nil)
        var claude = snapshot(usedPercent: 55)
        claude.baseLimits.fiveHour = LimitBucket(usedPercent: 40, windowMinutes: 300, resetAt: nil)
        let first = UsagePresentation(snapshot: codex, issue: nil, isRefreshing: false)
        let second = UsagePresentation(snapshot: claude, issue: nil, isRefreshing: false)
        let presentations: [UsageRing: UsagePresentation] = [.codex: first, .claude: second]
        return UsageRing.codex.limits(in: presentations) == codex.baseLimits
            && UsageRing.claude.limits(in: presentations) == claude.baseLimits
            && UsageRing.grok.limits(in: presentations) == BaseLimits()
    }

    private static func checkFailedFetchPresentation() -> Bool {
        _ = NSApplication.shared
        let controller = MenuContentViewController()
        _ = controller.view
        func labels(in view: NSView) -> [String] {
            (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap { labels(in: $0) }
        }
        let live = UsageSnapshotPolicy.resolve(result: UsageLoadResult(snapshot: snapshot(usedPercent: 20), issue: nil))
        controller.update([.codex: live, .claude: live, .grok: live], enabled: UsageRing.allCases)
        let failures: [UsageLoadResult] = [
            UsageLoadResult(snapshot: nil, issue: .unavailable),
            UsageLoadResult(snapshot: nil, issue: .signInExpired),
            UsageLoadResult(snapshot: nil, issue: .rateLimited),
        ]
        for failure in failures {
            let presentation = UsageSnapshotPolicy.resolve(result: failure)
            guard presentation.snapshot == nil, presentation.hasSignIn, !presentation.isRefreshing else { return false }
            controller.update([.codex: presentation, .claude: presentation, .grok: presentation], enabled: UsageRing.allCases)
            let text = labels(in: controller.view)
            let needsLogin = failure.issue == .signInExpired
            guard text.filter({ $0 == "Log in again" }).count == (needsLogin ? 3 : 0),
                  text.contains("Could not fetch Codex usage. Sign in to Codex, then refresh.") == needsLogin,
                  text.contains(needsLogin ? "Could not fetch Claude usage. Open Claude Code to renew its sign-in, then refresh." : "Usage temporarily unavailable"),
                  !needsLogin || text.contains("Could not fetch Grok Bot usage. Open Cursor or Grok Bot to renew its sign-in, then refresh."),
                  !text.contains(where: { $0.contains("%") || $0.contains("Updated ") }) else { return false }
            for provider in UsageRing.allCases {
                let limits = provider.limits(in: [provider: presentation])
                guard limits.fiveHour == nil, limits.weekly == nil else { return false }
            }
        }
        return true
    }

    private static func checkLiveSnapshotReplacement() -> Bool {
        var current = snapshot(usedPercent: 15)
        current.availableResetCount = 0
        let presentation = UsageSnapshotPolicy.resolve(
            result: UsageLoadResult(snapshot: current, issue: nil)
        )
        return presentation.snapshot == current && presentation.issue == nil
    }

    private static func snapshot(usedPercent: Double) -> UsageSnapshot {
        UsageSnapshot(
            planType: nil,
            baseLimits: BaseLimits(
                fiveHour: nil,
                weekly: LimitBucket(
                    usedPercent: usedPercent,
                    windowMinutes: 10_080,
                    resetAt: nil
                )
            ),
            additionalLimits: [],
            updatedAt: Date(timeIntervalSince1970: usedPercent)
        )
    }
}

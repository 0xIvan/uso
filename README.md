# Uso

App name: **Uso**. Repository name: `uso`.

A native macOS menu bar utility showing remaining Codex, Claude, Grok Bot, Cursor, and Antigravity subscription usage. Choose providers in Settings. Each provider has one icon with weekly or billing-cycle usage on the outer ring and 5-hour usage on the inner ring. Only reported limits appear: accounts without a 5-hour limit show no inner ring. Enabled providers appear side by side. Providers turned off in Settings are not read: Uso does not open their credentials, ask for Keychain access, or request their usage. Independent software, not affiliated with OpenAI, Anthropic, xAI, Anysphere (Cursor), or Google (Antigravity).

All rings use the same pace calculation: usage compared with the elapsed portion of its window. By default, green means up to 5 percentage points over pace, yellow means 5 to 10 points over, and red means more than 10 points over. Change where yellow and red start under **Pace colors** in Settings. When either usage limit reaches 0% remaining, that provider's rings become a red exclamation mark. Gray means pace is unavailable for a reported limit. The menu shows one bar per limit that shrinks as you use it, with a marker where it would be on pace. Click a reset time to switch every reset and expiry between its date and the time remaining. With all rings disabled, a small “u” button keeps Settings accessible. Choices persist between launches.

Providers without a local subscription sign-in are hidden from the menu bar and usage menu. Settings keeps your visibility preferences for when you sign in again. Failed fetches keep signed-in providers visible but hide usage values. An expired or rejected sign-in shows “Log in again” with provider-specific instructions; network and server failures show “Usage temporarily unavailable” and retry. If no provider is signed in, a small Uso button keeps Settings and Refresh accessible. Claude five-hour usage at 0% without a reset timestamp is shown as “Window not started.”

Uso checks each successful usage fetch for an increase in remaining allowance for every turned-on provider. It also checks Codex for newly granted redeemable resets. Each restored usage window gets its own alert, such as **Codex weekly limit reset!** or **Claude 5h limit reset!**, including unscheduled resets. New reset credits use **Codex reset available!**. The first reading establishes a baseline without alerting. Each provider’s last reading is saved locally and scoped to its account, so restarting does not repeat alerts or compare different accounts. Newly granted resets are detected by credit IDs when available, with a count comparison as fallback. Notifications are on by default; allow them when macOS asks. Toggle **Limit reset alerts** in Settings. Detection happens on the next refresh (normally every five minutes), on manual refresh, or after waking; Uso must be running. There are no alerts scheduled for expected reset timestamps. macOS notification settings and Focus determine how alerts appear.

## Install on another Mac

Open the DMG, drag **Uso** to **Applications**, eject the image, and open the app. No developer tools are required on the receiving Mac. The app appears in the menu bar with no Dock icon. Open Settings from its menu to choose rings.

Requires macOS 13+ on Apple Silicon or Intel, and a local Codex ChatGPT sign-in whose credentials are readable in `~/.codex/auth.json`. Keychain-only and API-key-only authentication are not supported. Uso does not sign in or renew Codex tokens itself. Claude usage requires a Claude Code subscription sign-in stored in the macOS Keychain or `~/.claude/.credentials.json`; API keys do not provide subscription limits.

See [installation and troubleshooting](docs/installation.txt) and [privacy](docs/privacy.md). Enable **Open at login** in Uso’s Settings to launch automatically when you sign in. If macOS requires approval, Uso opens Login Items in System Settings. After installing a Sparkle-enabled build, choose **Check for Updates…** in Uso’s Settings to download, install, and relaunch into a published update. Background checks and unattended installation are disabled. Older builds need one manual replacement to gain this feature.

## Build a shareable DMG

On the build Mac, install Xcode and select it with `xcode-select`. Run:

```bash
tools/package.sh --preview
```

This produces `dist/Uso-<version>-universal-preview.dmg` and a SHA-256 checksum. The package contains only the universal app, an Applications shortcut, and instructions. It does not contain your Codex credentials or history.

The preview is ad-hoc signed, not notarized. On the receiving Mac, macOS may block opening it. For a copy you trust, use System Settings > Privacy & Security > Open Anyway after attempting to open it. Do not disable Gatekeeper. The filename and included notice distinguish it from a notarized release.

## Development

```bash
tools/build.sh
"tmp/Uso.app/Contents/MacOS/Uso" --self-check
"tmp/Uso.app/Contents/MacOS/Uso" --preview tmp/menu-bar-preview.png
```

The build downloads checksum-pinned Sparkle 2.10.0 into ignored `tmp/dependencies`, embeds its framework and license, creates an arm64 + x86_64 app targeting macOS 13, and verifies its signature. CLI checks exit without launching the GUI. `--codex-home PATH` overrides the credential directory for verification.

Uso does not inspect `PATH` or execute the Codex or Claude CLI. It uses their
existing subscription sign-ins from the credential stores described below.
Signing defaults to ad-hoc; personal signing identities and notary profiles
are supplied through environment variables and are not embedded in the source.

`tools/install.sh` is the legacy developer installation path: it builds the app, installs it in Applications and creates a per-user LaunchAgent. `tools/uninstall.sh` removes that installation. DMG recipients should use the manual installation instructions instead.

## Public releases

The optional `tools/package.sh --release` path requires `CODE_SIGN_IDENTITY` set to a Developer ID Application certificate name and `NOTARY_PROFILE` set to an existing notarytool Keychain profile. It signs with hardened runtime, notarizes and staples the app and DMG, and checks Gatekeeper before placing the result in `dist`. It does not publish or upload to a download site. Notarization submits the built software to Apple.

See [release checks](docs/releasing.md) before using that path.

## Data sources

Uso requests `https://chatgpt.com/backend-api/wham/usage` every five minutes with the local access token and the account ID from `auth.json` in the `ChatGPT-Account-Id` header, so allowance is read for the same account selected in Codex. Requests use an ephemeral URL session. Failed fetches clear the displayed usage; local logs and previous readings are not used as fallback. These upstream interfaces can change.

When resets may be available, Uso also reads `/backend-api/wham/rate-limit-reset-credits` to show when the next available Codex reset expires. If that request fails, the usage summary still loads and the expiry shows as unavailable. The row is hidden when no resets are available.

**Use reset…** redeems the reset that expires first. After you confirm, Uso sends `POST /backend-api/wham/rate-limit-reset-credits/consume`, the request Codex's own `/usage` menu makes. Each confirmation has one request ID, so trying again after a lost response cannot use a second reset. Uso never uses a reset without confirmation. Other providers offer no reset that Uso can use: Claude Code has its own `/limit-reset` command, and the Grok Bot and Antigravity usage responses contain none. Cursor's have not been checked for one.

`UsageDecoder.swift` maps durations to five-hour and weekly buckets. `RingRenderer.swift` shares artwork between the menu bar and preview. `InterfaceStyle.swift` holds the type, colors, and controls shared by the menu and Settings. `HTTPTransport.swift` sends every provider request. `AppDelegate.swift` loads each provider on its own background queue, so a slow one does not delay the rest, and updates AppKit on the main thread.

Claude usage is read from `https://api.anthropic.com/api/oauth/usage` using the existing Claude Code OAuth access token. Claude refreshes every five minutes, when Refresh is clicked, and after the Mac wakes. Uso never renews Claude tokens: Claude Code rotates its refresh token on every renewal, so a second refresher invalidates Claude Code's login. When the access token has expired or is rejected, Uso runs a minimal Claude Code request (`claude -p --safe-mode --no-session-persistence --tools "" --model haiku`, at most every 15 minutes) so Claude Code renews its own login, then reads the new token. If Claude Code cannot be found or the request fails, Uso asks you to open Claude Code. Keychain takes precedence over the legacy file. Claude credentials are read-only. Tokens are never logged. Temporary network and rate-limit failures retry without instructing you to log in again. Rate-limited requests wait five minutes before retrying. These upstream interfaces may change.

Grok Bot weekly usage is read from `https://api2.cursor.sh/aiserver.v1.DashboardService/GetSandUsageStatus` using the access token the Grok Bot desktop app stores in `~/Library/Application Support/Grok Bot/sand-secrets.json`, decrypted with its `Grok Bot Safe Storage` Keychain password. macOS asks for access to that Keychain item; choose **Always Allow** so it does not ask again on each launch. If you deny the prompt or leave it unanswered, Uso does not ask again until you click Refresh. Grok Bot reports a single weekly limit, so it shows only an outer ring. Uso never renews Grok Bot tokens; when one expires, open Grok Bot. It refreshes on the same schedule as Claude.

Cursor and Grok Bot are one provider in Uso because they share an allowance. Settings has one switch for both and a choice of icon. Uso reads the chosen app's sign-in first and uses the other app's when the first is missing, expired, or reports no usage, so it may read both apps' credentials while this provider is on. A Cursor network error does not make it read Grok Bot's Keychain item. If your two allowances are separate, the icon also chooses which one you see. `CursorAllowanceClient.swift` holds these rules.

Cursor plan usage is read from `https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage`, the request Cursor's own usage display makes, using the access token the Cursor app stores under `cursorAuth/accessToken` in `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`. Uso opens that database read-only. Cursor reports one limit per billing cycle, so it shows only an outer ring sized to the cycle; the menu calls it Weekly or Monthly to match the cycle's length. Uso never renews Cursor tokens; when one expires, open Cursor. It refreshes on the same schedule as Claude.

Antigravity usage is read from the language server that the running Antigravity app (or Antigravity IDE) starts on your Mac, the same local server its Model Quota display uses. Uso finds that process, takes the local CSRF token it was started with, and calls `RetrieveUserQuotaSummary` and `GetUserStatus` on its loopback (`127.0.0.1`) HTTPS port, trusting the server's self-signed certificate only for loopback. Antigravity reports a weekly and a 5-hour limit for Gemini models and for Claude and GPT models; Uso shows the most constrained of each, weekly on the outer ring and 5-hour on the inner ring. The Antigravity IDE reports only per-model 5-hour quotas, so it shows only an inner ring. When neither is open, Uso runs the Antigravity CLI (`agy`, installed with `brew install --cask antigravity-cli`) as `agy -p /usage --output-format json`, which prints the same quota summary without sending a prompt. Uso runs it in a private temporary directory with auto-update turned off and browser launching blocked, stops it at once if it asks you to sign in, and stops any helper processes it leaves behind. Run `agy` once in a terminal to sign in. Without an open app, IDE, or signed-in CLI, Antigravity is hidden like a signed-out provider. Uso never reads or renews Antigravity's Google sign-in. It refreshes on the same schedule as Claude. These are internal Antigravity interfaces and may change.

## Claude integration status

Claude usage monitoring never modifies Claude Code's login credentials. Its only
inference is the minimal Claude Code request that lets Claude Code renew an expired login.
Anthropic's [authentication and credential-use guidance](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use)
restricts third-party use of subscription credentials. Permission for Uso's usage-only
integration has not been established. Claude support is experimental and can stop
working if the provider changes access.

## Support

Report problems at [GitHub Issues](https://github.com/0xIvan/uso/issues).
Include the Uso version, macOS version, provider, and steps to reproduce.
Do not attach credential files, tokens, passwords, or unredacted account details.

## Distribution terms

The compiled app is free to use for personal or commercial purposes. Source
rights are retained; this repository is not licensed as open-source software.
See [distribution terms](LICENSE).

## GitHub release workflow

Pushes to `main` run universal build checks, then automatically bump the patch
version and build number, push a release commit and tag, and start the release
workflow. It signs, notarizes, and verifies the DMG and Sparkle feed before
publishing a stable GitHub Release with the DMG, checksum, and both Sparkle feeds.
Installed apps can then discover the update. Failed checks prevent publication.
Pull requests run checks only. Superseded pushes are skipped in favor of the
newest commit. The bot's version commit does not trigger another release.

Pull `main` before your next change because automation writes the version commit
back to it. For a minor, major, or explicit version, use `tools/release.sh minor`,
`tools/release.sh major`, or `tools/release.sh VERSION` from a clean, fully pushed
default branch. Tagged release commits do not receive another automatic bump.
Use `--dry-run` to preview. To retry a failed release, rerun its Release workflow
or dispatch `release.yml` on the existing tag; do not create another version.

See [release setup and checks](docs/releasing.md) for the required secrets and
instructions for retrying a release job.

## In-app updates

Sparkle checks `https://github.com/0xIvan/uso/releases/latest/download/appcast-com.ivan.uso.xml`
when the user chooses **Check for Updates…** in Settings. GitHub resolves that URL to the
latest published stable release; drafts and prereleases are not offered.
The feed points to a version-specific DMG download. Both feed and archive are
verified with the public Ed25519 key embedded in `Info.plist`, in addition to
Apple code signing. No application credentials are included in update requests.
Builds using the old `local.codex.usage-rings` bundle ID need one manual replacement
to adopt `com.ivan.uso`; Sparkle cannot update across bundle IDs. The old feed
remains pinned to 0.2.10. New builds use their own feed and the same signing key.
Settings and reset-notification baselines are copied once, preserving any choices
already saved under the new ID. macOS notification authorization must be granted
again. See the installation instructions for preserving Open at login.

The Sparkle framework's third-party license is included in the app bundle at
`Contents/Resources/Sparkle-LICENSE.txt`.

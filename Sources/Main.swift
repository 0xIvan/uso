import AppKit
import Foundation

@main
enum UsoMain {
    static func main() {
        guard let options = CommandLineOptions.parse() else {
            fputs("Uso: invalid arguments. Use --help.\n", stderr)
            exit(2)
        }

        if options.showsHelp {
            print(CommandLineOptions.help)
            return
        }
        if options.runsSelfCheck {
            exit(SelfCheck.run() ? 0 : 1)
        }
        if let previewPath = options.previewPath {
            exit(renderPreview(path: previewPath, codexHome: options.codexHome) ? 0 : 1)
        }

        BundleIdentityMigration.migratePreferences()
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate(codexHome: options.codexHome, showsSettings: options.showsSettings)
        application.delegate = delegate
        application.run()
    }

    private static func renderPreview(path: URL, codexHome: URL) -> Bool {
        let settings = RingSettings()
        var results: [UsageRing: UsageLoadResult] = [:]
        for provider in settings.enabled {
            switch provider {
            case .codex: results[provider] = UsageClient(codexHome: codexHome).load()
            case .claude: results[provider] = ClaudeUsageClient().load()
            case .grok: results[provider] = GrokUsageClient().load()
            case .cursor: results[provider] = CursorUsageClient().load()
            case .antigravity: results[provider] = AntigravityUsageClient().load()
            }
        }
        let presentations = results.mapValues(UsageSnapshotPolicy.resolve(result:))
        let rings = settings.visible(presentations)
        let limits = rings.map { $0.limits(in: presentations) }
        do {
            let dimensions = try RingRenderer.writePreview(limits: limits, icons: rings.map(\.icon), to: path)
            print("Preview: \(path.path)")
            print("Dimensions: \(Int(dimensions.width))x\(Int(dimensions.height)) px (@2x)")
            for provider in UsageRing.allCases {
                guard let result = results[provider] else {
                    print("\(provider.title): Turned off")
                    continue
                }
                print("\(provider.title): \(result.snapshot?.source.rawValue ?? result.issue?.title(for: provider) ?? "Unavailable")")
            }
            return true
        } catch {
            fputs("Uso: could not write preview PNG.\n", stderr)
            return false
        }
    }
}
private struct CommandLineOptions {
    var codexHome: URL
    var previewPath: URL?
    var runsSelfCheck = false
    var showsHelp = false
    var showsSettings = false

    static let help = """
    Usage: Uso [--settings] [--self-check] [--preview PATH] [--codex-home PATH]

      --settings         Open ring settings on launch.
      --self-check       Run deterministic mapping and decoding checks, then exit.
      --preview PATH     Render enabled menu-bar rings to a PNG at 2x, then exit.
      --codex-home PATH  Override CODEX_HOME for CLI verification.
      --help             Show this help.
    """

    static func parse() -> CommandLineOptions? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let environmentHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        var options = CommandLineOptions(
            codexHome: URL(fileURLWithPath: environmentHome ?? home.appendingPathComponent(".codex").path)
        )
        var arguments = Array(CommandLine.arguments.dropFirst())

        while let argument = arguments.first {
            arguments.removeFirst()
            switch argument {
            case "--settings":
                options.showsSettings = true
            case "--self-check":
                options.runsSelfCheck = true
            case "--preview":
                guard let value = arguments.first else {
                    return nil
                }
                arguments.removeFirst()
                options.previewPath = URL(fileURLWithPath: value)
            case "--codex-home":
                guard let value = arguments.first else {
                    return nil
                }
                arguments.removeFirst()
                options.codexHome = URL(fileURLWithPath: value)
            case "--help", "-h":
                options.showsHelp = true
            default:
                return nil
            }
        }

        let modes = [options.runsSelfCheck, options.previewPath != nil, options.showsHelp, options.showsSettings].filter { $0 }.count
        return modes <= 1 ? options : nil
    }
}

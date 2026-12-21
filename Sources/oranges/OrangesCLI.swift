import ArgumentParser
import Foundation
import OrangesCore

extension HostRunner: ExpressibleByArgument {}
extension GraphicsBackend: ExpressibleByArgument {}
extension SyncMode: ExpressibleByArgument {}

@main
struct OrangesCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "oranges",
        abstract: "Run Windows games on Apple Silicon via x86-64 Wine (Rosetta 2 or experimental Rosemary).",
        version: "0.1.0",
        subcommands: [
            DashboardCommand.self,
            RunCommand.self,
            SteamCommand.self,
            GPTKCommand.self,
            BridgeCommand.self,
            ConfigCommand.self,
            KillCommand.self,
        ],
        defaultSubcommand: DashboardCommand.self
    )
}

struct RunCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a Steam game (by AppID) or a standalone Windows .exe. Bottles are created automatically."
    )

    @Argument(help: "Steam AppID (e.g. 17410) or path to a Windows .exe file.")
    var target: String

    @Option(name: .long, help: "Execution host: rosetta (default) or rosemary (experimental).")
    var runner: HostRunner?

    @Option(name: .long, help: "Graphics backend: d3dmetal, dxmt, dxvk, or wined3d.")
    var graphics: GraphicsBackend?

    @Option(name: .long, help: "Wine sync mode: msync, esync, or none.")
    var sync: SyncMode?

    @Option(name: .long, help: "Explicit executable path inside a Steam game's folder.")
    var exe: String?

    @Flag(name: .long, help: "Enable the Metal Performance HUD.")
    var hud: Bool = false

    @Flag(name: .long, help: "Enable Metal 4 mode for GPTK 4 / D3DMetal (D3DM_MTL4=1).")
    var metal4: Bool = false

    @Flag(name: .long, help: "Print the launch plan without executing.")
    var dryRun: Bool = false

    @Argument(parsing: .captureForPassthrough, help: "Arguments forwarded to the game executable.")
    var gameArgs: [String] = []

    mutating func run() throws {
        let paths = OrangesPaths()
        let manager = BottleManager(paths: paths)
        let launcher = GameLauncher(paths: paths)
        let global = manager.loadGlobalConfig()
        let steamRoot = global.steamRoot.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? paths.defaultSteamRoot

        let isSteamAppID = !target.isEmpty && target.allSatisfy(\.isNumber)
        var bottle: BottleConfig
        let created: Bool
        let targetExe: URL

        if isSteamAppID {
            let library = SteamLibrary(steamRoot: steamRoot)
            guard let game = library.findGame(appID: target) else {
                throw OrangesError.steamGameNotFound(appID: target)
            }

            let provisioned = try manager.ensureBottle(
                for: game,
                overrideRunner: runner,
                overrideGraphics: graphics
            )
            bottle = provisioned.config
            created = provisioned.created

            if let exeOverride = exe {
                let normalized = InputPathParser.normalize(exeOverride)
                let candidate: URL
                if normalized.hasPrefix("/") {
                    candidate = URL(fileURLWithPath: normalized)
                } else {
                    let inGame = game.installURL.appendingPathComponent(normalized)
                    candidate = FileManager.default.fileExists(atPath: inGame.path)
                        ? inGame
                        : URL(fileURLWithPath: normalized)
                }
                guard FileManager.default.fileExists(atPath: candidate.path) else {
                    throw OrangesError.executableNotFound(candidate.path)
                }
                targetExe = candidate
                bottle.executablePath = candidate.path
            } else if let savedExe = bottle.executablePath, FileManager.default.fileExists(atPath: savedExe) {
                targetExe = URL(fileURLWithPath: savedExe)
            } else {
                guard let best = library.candidateExecutables(in: game).first else {
                    throw OrangesError.executableNotFound("No .exe found in \(game.installURL.path). Pass --exe <path>.")
                }
                targetExe = best
                bottle.executablePath = best.path
            }
        } else {
            let exeURL = URL(fileURLWithPath: InputPathParser.normalize(target))
            guard FileManager.default.fileExists(atPath: exeURL.path) else {
                throw OrangesError.executableNotFound(exeURL.path)
            }
            let provisioned = try manager.ensureBottle(
                forExecutable: exeURL,
                overrideRunner: runner,
                overrideGraphics: graphics
            )
            bottle = provisioned.config
            created = provisioned.created
            targetExe = exeURL
        }

        if let sync { bottle.sync = sync }
        if hud { bottle.metalHUD = true }
        if metal4 { bottle.enableMetal4 = true }
        try manager.saveBottle(bottle)

        if created {
            print("Created automatic bottle: \(bottle.id) (\(bottle.name))")
        }

        let wineBinary = try launcher.resolveWineBinary(globalConfig: global)
        let rosemaryBinary: URL? = (bottle.runner == .rosemary)
            ? try launcher.resolveRosemaryBinary(globalConfig: global)
            : nil

        let forwardedArgs = gameArgs.first == "--" ? Array(gameArgs.dropFirst()) : gameArgs

        if dryRun {
            let plan = try launcher.buildLaunchPlan(
                bottle: bottle,
                targetExecutable: targetExe,
                gameArguments: forwardedArgs,
                wineBinary: wineBinary,
                rosemaryBinary: rosemaryBinary,
                steamRoot: steamRoot
            )
            print("Bottle:   \(bottle.id) (\(paths.bottleDirectory(for: bottle.id).path))")
            print("Runner:   \(bottle.runner.rawValue)")
            print("Graphics: \(bottle.graphics.rawValue)")
            print("Sync:     \(bottle.sync.rawValue)")
            print("Bridge:   \(plan.usesSteamBridge ? "enabled (lsteamclient)" : "direct")")
            print("Log:      \(plan.logFile.path)")
            print("Command:  \(plan.executable.path) \(plan.arguments.joined(separator: " "))")
            let displayKeys = [
                "WINEPREFIX", "WINEMSYNC", "WINEESYNC", "ROSETTA_ADVERTISE_AVX",
                "D3DM_ENABLE_METALFX", "D3DM_MTL4", "DXMT_ENABLE_NVEXT",
                "MTL_HUD_ENABLED", "WINEDLLOVERRIDES", "WINEDLLPATH",
                "SteamAppId", "SteamGameId", "ORANGES_STEAMCLIENT_DYLIB", "ORANGES_GPTK_DIR",
            ]
            print("Env:")
            for key in displayKeys {
                if let val = plan.environment[key] {
                    print("  \(key)=\(val)")
                }
            }
            return
        }

        if isSteamAppID {
            let bridgeStatus = launcher.steamBridge.status()
            if bridgeStatus.isReady && !bridgeStatus.isNativeSteamRunning {
                print("Warning: Native macOS Steam is not running. Start Steam so lsteamclient can authenticate.")
            }
        }

        print("Launching \(bottle.name) [runner=\(bottle.runner.rawValue), graphics=\(bottle.graphics.rawValue), sync=\(bottle.sync.rawValue)]...")
        if bottle.runner == .rosemary {
            print("Note: Rosemary is experimental. Logs: \(paths.logFile(for: bottle.id).path)")
        }

        let result = try launcher.launch(
            bottle: bottle,
            targetExecutable: targetExe,
            gameArguments: forwardedArgs,
            steamRootOverride: steamRoot,
            streamOutput: true
        )
        if result.exitCode != 0 {
            throw ExitCode(result.exitCode)
        }
    }
}

struct SteamCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "steam",
        abstract: "Inspect installed Steam games and manage their automatic bottles.",
        subcommands: [SteamListCommand.self, SteamResetCommand.self],
        defaultSubcommand: SteamListCommand.self
    )
}

struct SteamListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List downloaded Windows Steam games detected across your Steam libraries."
    )

    @Option(name: .long, help: "Override the Steam root directory.")
    var steamRoot: String?

    @Flag(name: .long, help: "Include all Steam manifests, even non-Windows or missing installs.")
    var all: Bool = false

    mutating func run() throws {
        let paths = OrangesPaths()
        let manager = BottleManager(paths: paths)
        let global = manager.loadGlobalConfig()

        let root = steamRoot.map { URL(fileURLWithPath: InputPathParser.normalize($0), isDirectory: true) }
            ?? global.steamRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? paths.defaultSteamRoot

        let library = SteamLibrary(steamRoot: root)
        let games = all ? library.listGames() : library.listDownloadedWindowsGames()

        if games.isEmpty {
            print("No Steam games found under \(root.path).")
            print("If your Steam library lives elsewhere, pass --steam-root or run `oranges config --steam-root <path>`.")
            return
        }

        print("AppID\tBottle\tName")
        for game in games {
            let status = manager.bottleExists(id: game.bottleID) ? "ready" : "auto"
            print("\(game.appID)\t[\(status)]\t\(game.name)")
        }
    }
}

struct SteamResetCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reset",
        abstract: "Stop and delete a Steam game's automatic bottle."
    )

    @Argument(help: "Steam AppID to reset.")
    var appID: String

    mutating func run() throws {
        let paths = OrangesPaths()
        let manager = BottleManager(paths: paths)
        let launcher = GameLauncher(paths: paths)
        let bottleID = "steam-\(appID)"

        guard manager.bottleExists(id: bottleID) else {
            print("No bottle exists for Steam AppID \(appID).")
            return
        }

        try? launcher.killBottle(id: bottleID)
        try manager.deleteBottle(id: bottleID)
        print("Reset bottle \(bottleID). It will be recreated cleanly next time you run `oranges run \(appID)`.")
    }
}

struct GPTKCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "gptk",
        abstract: "Import and inspect your Apple Game Porting Toolkit / D3DMetal DMG.",
        subcommands: [GPTKImportCommand.self, GPTKStatusCommand.self],
        defaultSubcommand: GPTKStatusCommand.self
    )
}

struct GPTKImportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Import D3DMetal from a user-downloaded 'Evaluation environment for Windows games' .dmg or mounted volume."
    )

    @Argument(help: "Path to the .dmg file or mounted /Volumes/... directory.")
    var path: String

    mutating func run() throws {
        let sourceURL = URL(fileURLWithPath: InputPathParser.normalize(path))
        let importer = GPTKImporter()
        print("Importing D3DMetal payload from \(sourceURL.path)...")
        let meta = try importer.importPayload(from: sourceURL)
        print("Imported \(meta.sourceName)")
        print("  External: \(meta.externalFiles.joined(separator: ", "))")
        print("  Shims:    \(meta.wineShims.count) files")
    }
}

struct GPTKStatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Check whether D3DMetal (GPTK) has been imported."
    )

    mutating func run() throws {
        let paths = OrangesPaths()
        let importer = GPTKImporter(paths: paths)

        guard importer.isImported() else {
            print("D3DMetal: NOT IMPORTED")
            print("Download 'Evaluation environment for Windows games' from \(DashboardCommand.gptkDownloadURL)")
            print("Then run: oranges gptk import <path-to.dmg>")
            return
        }

        print("D3DMetal: READY (\(paths.gptkDirectory.path))")
        if let meta = importer.loadMetadata() {
            print("  Source:   \(meta.sourceName)")
            print("  Imported: \(ISO8601DateFormatter().string(from: meta.importedAt))")
            print("  External: \(meta.externalFiles.joined(separator: ", "))")
            print("  Shims:    \(meta.wineShims.count) files")
        }
    }
}

struct BridgeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bridge",
        abstract: "Inspect the macOS lsteamclient Steam bridge for Steam-DRM games.",
        subcommands: [BridgeStatusCommand.self],
        defaultSubcommand: BridgeStatusCommand.self
    )
}

struct BridgeStatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Check native Steam detection and lsteamclient bridge installation."
    )

    mutating func run() throws {
        let paths = OrangesPaths()
        let bridge = SteamBridge(paths: paths)
        try? bridge.installBundledBridgeIfNeeded()
        let status = bridge.status()

        print("Steam Bridge: \(status.isReady ? "READY" : "NOT READY")")
        print("  Bridge directory:              \(status.bridgeDirectory.path)")
        print("  Native steamclient.dylib:      \(status.nativeSteamDylib?.path ?? "not found")")
        print("  Native Steam running:          \(status.isNativeSteamRunning ? "yes" : "no")")
        print("  x86_64-unix/lsteamclient.so:   \(status.hasUnixModule ? "present" : "missing")")
        print("  x86_64-windows/lsteamclient.dll: \(status.hasWin64DLL ? "present" : "missing")")
        print("  i386-windows/lsteamclient.dll:   \(status.hasWin32DLL ? "present (32-bit ready)" : "missing")")
        print("  steam.exe helper:              \(status.steamHelperExe != nil ? "present" : "missing")")

        if let meta = bridge.loadMetadata() {
            print("  Proton commit: \(meta.protonCommit)")
            print("  Built at:      \(ISO8601DateFormatter().string(from: meta.builtAt))")
        }

        if !status.isInstalled {
            print("\nTo build the bridge on macOS:")
            print("  WINE_SRC=/path/to/wine-source ./scripts/build-steam-bridge.sh")
        }
    }
}

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "View or update global Oranges defaults."
    )

    @Option(name: .long, help: "Path to x86-64 wine64 binary.")
    var wine: String?

    @Option(name: .long, help: "Path to rosemary binary (experimental).")
    var rosemary: String?

    @Option(name: .long, help: "Path to Steam root directory.")
    var steamRoot: String?

    @Option(name: .long, help: "Default execution host (rosetta or rosemary).")
    var runner: HostRunner?

    @Option(name: .long, help: "Default graphics backend (d3dmetal, dxmt, dxvk, wined3d).")
    var graphics: GraphicsBackend?

    @Option(name: .long, help: "Default sync mode (msync, esync, none).")
    var sync: SyncMode?

    mutating func run() throws {
        let manager = BottleManager()
        var config = manager.loadGlobalConfig()
        var changed = false

        if let wine { config.winePath = InputPathParser.normalize(wine); changed = true }
        if let rosemary { config.rosemaryPath = InputPathParser.normalize(rosemary); changed = true }
        if let steamRoot { config.steamRoot = InputPathParser.normalize(steamRoot); changed = true }
        if let runner { config.defaultRunner = runner; changed = true }
        if let graphics { config.defaultGraphics = graphics; changed = true }
        if let sync { config.defaultSync = sync; changed = true }

        if changed {
            try manager.saveGlobalConfig(config)
            print("Updated global config.")
        }

        print("wine:       \(config.winePath ?? "(auto-detect)")")
        print("rosemary:   \(config.rosemaryPath ?? "(auto-detect)")")
        print("steamRoot:  \(config.steamRoot ?? OrangesPaths().defaultSteamRoot.path)")
        print("runner:     \(config.defaultRunner.rawValue)")
        print("graphics:   \(config.defaultGraphics.rawValue)")
        print("sync:       \(config.defaultSync.rawValue)")
    }
}

struct KillCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kill",
        abstract: "Terminate a running game's wineserver by Steam AppID or bottle ID."
    )

    @Argument(help: "Steam AppID (e.g. 17410) or full bottle ID (e.g. steam-17410).")
    var target: String

    mutating func run() throws {
        guard !target.isEmpty else {
            throw OrangesError.invalidBottleID(target)
        }
        let bottleID = target.allSatisfy(\.isNumber) ? "steam-\(target)" : target
        let launcher = GameLauncher()
        try launcher.killBottle(id: bottleID)
        print("Sent wineserver -k to \(bottleID).")
    }
}

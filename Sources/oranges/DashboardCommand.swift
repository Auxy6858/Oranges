import ArgumentParser
import Foundation
import OrangesCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct DashboardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "dashboard",
        abstract: "Open the interactive Steam Windows games & GPTK dashboard."
    )

    static let gptkDownloadURL = "https://developer.apple.com/games/game-porting-toolkit/"

    @Option(name: .long, help: "Override the Steam root directory.")
    var steamRoot: String?

    mutating func run() throws {
        let paths = OrangesPaths()
        let manager = BottleManager(paths: paths)
        let launcher = GameLauncher(paths: paths)
        let importer = GPTKImporter(paths: paths)
        let bridge = SteamBridge(paths: paths)
        try? bridge.installBundledBridgeIfNeeded()

        var global = manager.loadGlobalConfig()
        let rootURL = steamRoot.map { URL(fileURLWithPath: InputPathParser.normalize($0), isDirectory: true) }
            ?? global.steamRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? paths.defaultSteamRoot

        guard isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0 else {
            let games = SteamLibrary(steamRoot: rootURL).listDownloadedWindowsGames()
            let bridgeStatus = bridge.status(checkRunningProcess: false)
            print("Oranges v0.1.0")
            print("Runner:       \(global.defaultRunner.rawValue)")
            print("Graphics:     \(global.defaultGraphics.rawValue)")
            print("D3DMetal:     \(importer.isImported() ? "READY" : "NOT IMPORTED")")
            print("Steam Bridge: \(bridgeStatus.isReady ? "READY" : "NOT BUILT")")
            print("Windows Steam games (\(games.count)):")
            for game in games {
                let status = manager.bottleExists(id: game.bottleID) ? "ready" : "auto"
                print("  [\(status)] \(game.name) (\(game.appID))")
            }
            return
        }

        var selectedIndex = 0
        var sessionRunnerOverride: HostRunner?
        var sessionGraphicsOverride: GraphicsBackend?

        while true {
            global = manager.loadGlobalConfig()
            let library = SteamLibrary(steamRoot: rootURL)
            let games = library.listDownloadedWindowsGames()
            let gptkReady = importer.isImported()
            let bridgeStatus = bridge.status(checkRunningProcess: false)
            let wineDetected = (try? launcher.resolveWineBinary(globalConfig: global)) != nil

            var items: [MenuItem] = games.map { .game($0) }
            items.append(.importGPTK)
            items.append(.quit)

            if selectedIndex >= items.count {
                selectedIndex = max(0, items.count - 1)
            }

            let action: MenuItem? = TerminalUI.withRawMode {
                while true {
                    render(
                        games: games,
                        items: items,
                        selectedIndex: selectedIndex,
                        manager: manager,
                        global: global,
                        gptkReady: gptkReady,
                        bridgeReady: bridgeStatus.isReady,
                        wineDetected: wineDetected,
                        steamRoot: rootURL
                    )

                    guard let key = TerminalUI.readKey() else {
                        return .quit
                    }

                    switch key {
                    case .up:
                        selectedIndex = (selectedIndex - 1 + items.count) % items.count
                    case .down:
                        selectedIndex = (selectedIndex + 1) % items.count
                    case .enter:
                        return items[selectedIndex]
                    case .char("r"), .char("R"):
                        let next: HostRunner = (global.defaultRunner == .rosetta) ? .rosemary : .rosetta
                        global.defaultRunner = next
                        sessionRunnerOverride = next
                        try? manager.saveGlobalConfig(global)
                    case .char("g"), .char("G"):
                        let all = GraphicsBackend.allCases
                        if let idx = all.firstIndex(of: global.defaultGraphics) {
                            let next = all[(idx + 1) % all.count]
                            global.defaultGraphics = next
                            sessionGraphicsOverride = next
                            try? manager.saveGlobalConfig(global)
                        }
                    case .char("q"), .char("Q"), .escape, .interrupt:
                        return .quit
                    default:
                        break
                    }
                }
            }

            TerminalUI.clearScreen()
            guard let action else { break }

            switch action {
            case .quit:
                return
            case .importGPTK:
                runGPTKImportFlow(importer: importer, manager: manager, global: &global)
            case .game(let game):
                runGameFlow(
                    game: game,
                    library: library,
                    manager: manager,
                    launcher: launcher,
                    global: global,
                    steamRoot: rootURL,
                    runnerOverride: sessionRunnerOverride,
                    graphicsOverride: sessionGraphicsOverride
                )
            }
        }
    }

    private func render(
        games: [SteamGame],
        items: [MenuItem],
        selectedIndex: Int,
        manager: BottleManager,
        global: GlobalConfig,
        gptkReady: Bool,
        bridgeReady: Bool,
        wineDetected: Bool,
        steamRoot: URL
    ) {
        let bold = "\u{001B}[1m"
        let reset = "\u{001B}[0m"
        let dim = "\u{001B}[2m"
        let orange = "\u{001B}[38;5;208m"
        let green = "\u{001B}[32m"
        let yellow = "\u{001B}[33m"
        let cyan = "\u{001B}[36m"
        let reverse = "\u{001B}[7m"

        var out = "\u{001B}[2J\u{001B}[H"
        out += "\(bold)\(orange)Oranges\(reset) \(dim)— Windows Games on Apple Silicon\(reset)\r\n"
        out += "\(dim)────────────────────────────────────────────────────────────────\(reset)\r\n"

        let wineBadge = wineDetected ? "\(green)ready\(reset)" : "\(yellow)missing\(reset)"
        let gptkBadge = gptkReady ? "\(green)READY\(reset)" : "\(yellow)NOT IMPORTED\(reset)"
        let bridgeBadge = bridgeReady ? "\(green)READY\(reset)" : "\(yellow)NOT BUILT\(reset)"
        let runnerBadge = global.defaultRunner == .rosetta
            ? "\(cyan)rosetta\(reset)"
            : "\(yellow)rosemary (exp)\(reset)"

        out += "Wine: \(wineBadge)   Runner: \(runnerBadge)   Graphics: \(cyan)\(global.defaultGraphics.rawValue)\(reset)\r\n"
        out += "D3DMetal: \(gptkBadge)   Steam Bridge: \(bridgeBadge)\r\n"
        out += "\(dim)Steam root: \(steamRoot.path)\(reset)\r\n\r\n"

        out += "\(bold)Downloaded Windows Steam Games\(reset)\r\n"
        if games.isEmpty {
            out += "  \(dim)(No downloaded Windows games found in Steam library)\(reset)\r\n"
        }

        for (index, item) in items.enumerated() {
            if index == games.count {
                out += "\r\n\(bold)Actions\(reset)\r\n"
            }

            let isSelected = (index == selectedIndex)
            let prefix = isSelected ? "\(orange)›\(reset) " : "  "

            let line: String
            switch item {
            case .game(let game):
                let bottleStatus = manager.bottleExists(id: game.bottleID) ? "[ready]" : "[auto]"
                line = "\(game.name) \(dim)(\(game.appID)) \(bottleStatus)\(reset)"
            case .importGPTK:
                let tag = gptkReady ? "\(dim)(re-import / update)\(reset)" : "\(yellow)(setup D3DMetal)\(reset)"
                line = "Import GPTK / D3DMetal \(tag)"
            case .quit:
                line = "Quit"
            }

            if isSelected {
                out += "\(prefix)\(reverse) \(line) \(reset)\r\n"
            } else {
                out += "\(prefix)\(line)\r\n"
            }
        }

        out += "\r\n\(dim)↑/↓ Navigate   Enter Select   r Toggle Runner   g Cycle Graphics   q Quit\(reset)\r\n"
        fputs(out, stdout)
        fflush(stdout)
    }

    private func runGPTKImportFlow(
        importer: GPTKImporter,
        manager: BottleManager,
        global: inout GlobalConfig
    ) {
        print("Import Apple Game Porting Toolkit (D3DMetal)")
        print("────────────────────────────────────────────")
        print("1. Open this URL in your browser and sign in with a free Apple Account:")
        print("   \(Self.gptkDownloadURL)")
        print("2. Download the \"Evaluation environment for Windows games\" (.dmg).")
        print("3. Drag and drop the downloaded .dmg into this terminal window and press Enter.")
        print("   (Press Enter on an empty line to cancel.)\n")

        print("DMG path: ", terminator: "")
        fflush(stdout)

        guard let rawLine = readLine() else { return }
        let normalized = InputPathParser.normalize(rawLine)
        guard !normalized.isEmpty else {
            print("\nCancelled.")
            waitForEnter()
            return
        }

        let sourceURL = URL(fileURLWithPath: normalized)
        print("\nExtracting D3DMetal from \(sourceURL.path)...")

        do {
            let meta = try importer.importPayload(from: sourceURL)
            global.defaultGraphics = .d3dmetal
            try manager.saveGlobalConfig(global)

            print("Done! D3DMetal is set up and ready.")
            print("  Source:   \(meta.sourceName)")
            print("  External: \(meta.externalFiles.joined(separator: ", "))")
            print("  Shims:    \(meta.wineShims.count) matched DLL/SO files")
            print("  Default graphics backend updated to: d3dmetal")
        } catch {
            print("Import failed: \(error.localizedDescription)")
        }

        waitForEnter()
    }

    private func runGameFlow(
        game: SteamGame,
        library: SteamLibrary,
        manager: BottleManager,
        launcher: GameLauncher,
        global: GlobalConfig,
        steamRoot: URL,
        runnerOverride: HostRunner?,
        graphicsOverride: GraphicsBackend?
    ) {
        do {
            let (bottle, created) = try manager.ensureBottle(
                for: game,
                overrideRunner: runnerOverride,
                overrideGraphics: graphicsOverride
            )
            var updatedBottle = bottle

            let targetExe: URL
            if let saved = updatedBottle.executablePath, FileManager.default.fileExists(atPath: saved) {
                targetExe = URL(fileURLWithPath: saved)
            } else {
                guard let best = library.candidateExecutables(in: game).first else {
                    throw OrangesError.executableNotFound("No .exe found in \(game.installURL.path).")
                }
                targetExe = best
                updatedBottle.executablePath = best.path
                try manager.saveBottle(updatedBottle)
            }

            if created {
                print("Created automatic bottle: \(updatedBottle.id)")
            }

            let bridgeStatus = launcher.steamBridge.status()
            if bridgeStatus.isReady && !bridgeStatus.isNativeSteamRunning {
                print("Warning: Native macOS Steam is not running. Start Steam so msteamclient can authenticate.\n")
            }

            print("Launching \(updatedBottle.name) [runner=\(updatedBottle.runner.rawValue), graphics=\(updatedBottle.graphics.rawValue), sync=\(updatedBottle.sync.rawValue)]...\n")

            if updatedBottle.runner == .rosemary {
                print("Note: Rosemary is experimental. Logs: \(launcher.paths.logFile(for: updatedBottle.id).path)\n")
            }

            let result = try launcher.launch(
                bottle: updatedBottle,
                targetExecutable: targetExe,
                steamRootOverride: steamRoot,
                streamOutput: true
            )
            print("\n\(updatedBottle.name) exited with code \(result.exitCode).")
        } catch {
            print("Launch failed: \(error.localizedDescription)")
            if global.winePath == nil {
                print("Tip: Set your x86-64 Wine binary with `oranges config --wine <path>`.")
            }
        }

        waitForEnter()
    }

    private func waitForEnter() {
        print("\nPress Enter to return to the dashboard...", terminator: "")
        fflush(stdout)
        _ = readLine()
    }

    private enum MenuItem {
        case game(SteamGame)
        case importGPTK
        case quit
    }
}

enum TerminalKey: Equatable {
    case up
    case down
    case enter
    case escape
    case interrupt
    case char(Character)
}

enum TerminalUI {
    static func clearScreen() {
        fputs("\u{001B}[2J\u{001B}[H", stdout)
        fflush(stdout)
    }

    static func withRawMode<T>(_ body: () -> T) -> T {
        var original = termios()
        tcgetattr(STDIN_FILENO, &original)

        var raw = original
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutablePointer(to: &raw.c_cc) { ptr in
            ptr.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                cc[Int(VMIN)] = 1
                cc[Int(VTIME)] = 0
            }
        }

        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        fputs("\u{001B}[?25l", stdout)
        fflush(stdout)

        defer {
            fputs("\u{001B}[?25h", stdout)
            fflush(stdout)
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
        }

        return body()
    }

    static func readKey() -> TerminalKey? {
        var byte: UInt8 = 0
        guard read(STDIN_FILENO, &byte, 1) == 1 else { return nil }

        if byte == 0x03 {
            return .interrupt
        }

        if byte == 0x0A || byte == 0x0D {
            return .enter
        }

        if byte == 0x1B {
            var next: [UInt8] = [0, 0]
            if readWithShortTimeout(&next[0]), next[0] == 0x5B || next[0] == 0x4F {
                if readWithShortTimeout(&next[1]) {
                    if next[1] == 0x41 { return .up }
                    if next[1] == 0x42 { return .down }
                }
            }
            return .escape
        }

        return .char(Character(UnicodeScalar(byte)))
    }

    private static func readWithShortTimeout(_ out: inout UInt8) -> Bool {
        var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        guard poll(&pfd, 1, 25) > 0 else { return false }
        return read(STDIN_FILENO, &out, 1) == 1
    }
}

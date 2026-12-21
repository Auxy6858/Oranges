import Foundation

public struct LaunchPlan: Sendable, Equatable {
    public let executable: URL
    public let arguments: [String]
    public let environment: [String: String]
    public let currentDirectory: URL?
    public let logFile: URL
    public let usesSteamBridge: Bool

    public init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?,
        logFile: URL,
        usesSteamBridge: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.logFile = logFile
        self.usesSteamBridge = usesSteamBridge
    }
}

public struct GameLauncher: Sendable {
    public let paths: OrangesPaths
    public let bottleManager: BottleManager
    public let steamBridge: SteamBridge

    public init(paths: OrangesPaths = OrangesPaths()) {
        self.paths = paths
        self.bottleManager = BottleManager(paths: paths)
        self.steamBridge = SteamBridge(paths: paths)
    }

    public func resolveWineBinary(globalConfig: GlobalConfig) throws -> URL {
        let fm = FileManager.default
        var candidates: [String] = []

        if let configured = globalConfig.winePath, !configured.isEmpty {
            candidates.append(configured)
        }
        if let envWine = ProcessInfo.processInfo.environment["ORANGES_WINE_PATH"], !envWine.isEmpty {
            candidates.append(envWine)
        }

        candidates.append(contentsOf: [
            paths.enginesDirectory.appendingPathComponent("wine/bin/wine64").path,
            "/usr/local/bin/wine64",
            "/usr/local/opt/game-porting-toolkit/bin/wine64",
            "/opt/homebrew/bin/wine64",
            "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine",
        ])

        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }

        throw OrangesError.wineNotFound(searched: candidates)
    }

    public func resolveRosemaryBinary(globalConfig: GlobalConfig) throws -> URL {
        let fm = FileManager.default
        let configured = globalConfig.rosemaryPath
            ?? ProcessInfo.processInfo.environment["ORANGES_ROSEMARY_PATH"]

        var candidates: [String] = []
        if let configured, !configured.isEmpty {
            candidates.append(configured)
        }
        candidates.append(contentsOf: [
            paths.enginesDirectory.appendingPathComponent("rosemary/rosemary").path,
            "/opt/homebrew/bin/rosemary",
            "/usr/local/bin/rosemary",
        ])

        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }

        throw OrangesError.rosemaryNotFound(expected: configured)
    }

    public func resolveWineserverBinary(nextTo wineBinary: URL) -> URL {
        wineBinary.deletingLastPathComponent().appendingPathComponent("wineserver")
    }

    public func buildLaunchPlan(
        bottle: BottleConfig,
        targetExecutable: URL,
        gameArguments: [String] = [],
        wineBinary: URL,
        rosemaryBinary: URL? = nil,
        steamRoot: URL? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> LaunchPlan {
        let bridgeStatus = steamBridge.status(checkRunningProcess: false)
        let shouldUseBridge = bottle.steamAppID != nil && bridgeStatus.isInstalled

        var wineArgs: [String] = [wineBinary.path]
        if shouldUseBridge, let helper = bridgeStatus.steamHelperExe {
            wineArgs.append(helper.path)
        }
        wineArgs.append(targetExecutable.path)
        wineArgs.append(contentsOf: gameArguments)

        let (hostURL, hostArgs) = try wrapCommand(
            runner: bottle.runner,
            commandArgs: wineArgs,
            rosemaryBinary: rosemaryBinary
        )

        let env = buildEnvironment(
            bottle: bottle,
            steamRoot: steamRoot ?? paths.defaultSteamRoot,
            useSteamBridge: shouldUseBridge,
            baseEnvironment: baseEnvironment
        )

        return LaunchPlan(
            executable: hostURL,
            arguments: hostArgs,
            environment: env,
            currentDirectory: targetExecutable.deletingLastPathComponent(),
            logFile: paths.logFile(for: bottle.id),
            usesSteamBridge: shouldUseBridge
        )
    }

    public func buildEnvironment(
        bottle: BottleConfig,
        steamRoot: URL? = nil,
        useSteamBridge: Bool = false,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = baseEnvironment
        env["WINEPREFIX"] = paths.bottleDirectory(for: bottle.id).path

        switch bottle.sync {
        case .msync:
            env["WINEMSYNC"] = "1"
            env.removeValue(forKey: "WINEESYNC")
        case .esync:
            env["WINEESYNC"] = "1"
            env.removeValue(forKey: "WINEMSYNC")
        case .none:
            env.removeValue(forKey: "WINEMSYNC")
            env.removeValue(forKey: "WINEESYNC")
        }

        if bottle.runner == .rosetta && bottle.advertiseAVX2 {
            env["ROSETTA_ADVERTISE_AVX"] = "1"
        }

        if bottle.metalHUD {
            env["MTL_HUD_ENABLED"] = "1"
        }

        var dllSearchPaths: [String] = []
        var dllOverrides: [String] = []

        switch bottle.graphics {
        case .d3dmetal:
            if bottle.enableMetalFX {
                env["D3DM_ENABLE_METALFX"] = "1"
                dllOverrides.append("nvngx=b")
            }
            if bottle.enableMetal4 {
                env["D3DM_MTL4"] = "1"
            }
            if GPTKImporter(paths: paths).isImported() {
                env["ORANGES_GPTK_DIR"] = paths.gptkDirectory.path
                dllSearchPaths.append(paths.gptkWineDirectory.path)
            }
            dllOverrides.append("d3d10core,d3d11,d3d12,dxgi=b")
        case .dxmt:
            if bottle.enableMetalFX {
                env["DXMT_ENABLE_NVEXT"] = "1"
            }
            dllOverrides.append("d3d10core,d3d11,dxgi=n,b")
        case .dxvk:
            dllOverrides.append("d3d9,d3d10core,d3d11,dxgi=n,b")
        case .wined3d:
            dllOverrides.append("d3d9,d3d10core,d3d11,d3d12,dxgi=b")
        }

        if useSteamBridge, let appID = bottle.steamAppID {
            let bridgeEnv = steamBridge.environmentVariables(
                appID: appID,
                bottleID: bottle.id,
                steamRoot: steamRoot ?? paths.defaultSteamRoot,
                existingDLLPath: nil
            )
            for (key, value) in bridgeEnv where key != "WINEDLLPATH" {
                env[key] = value
            }
            dllSearchPaths.append(steamBridge.activeWineDirectory.path)
            dllOverrides.append("lsteamclient=b")
        }

        if let existingDLLPath = env["WINEDLLPATH"], !existingDLLPath.isEmpty {
            dllSearchPaths.append(existingDLLPath)
        }
        if !dllSearchPaths.isEmpty {
            env["WINEDLLPATH"] = dllSearchPaths.joined(separator: ":")
        }

        if !dllOverrides.isEmpty {
            env["WINEDLLOVERRIDES"] = dllOverrides.joined(separator: ";")
        }

        for (key, value) in bottle.extraEnv {
            env[key] = value
        }

        return env
    }

    public func initializePrefixIfNeeded(
        bottle: BottleConfig,
        wineBinary: URL,
        rosemaryBinary: URL? = nil,
        streamOutput: Bool = false
    ) throws {
        let systemReg = paths.bottleDirectory(for: bottle.id).appendingPathComponent("system.reg")
        guard !FileManager.default.fileExists(atPath: systemReg.path) else { return }

        let (hostURL, args) = try wrapCommand(
            runner: bottle.runner,
            commandArgs: [wineBinary.path, "wineboot", "--init"],
            rosemaryBinary: rosemaryBinary
        )

        let result = try ProcessRunner.run(
            executable: hostURL,
            arguments: args,
            environment: buildEnvironment(bottle: bottle),
            logFile: paths.logFile(for: bottle.id),
            streamOutput: streamOutput
        )
        if result.exitCode != 0 {
            throw OrangesError.processFailed(
                command: "wineboot --init",
                exitCode: result.exitCode,
                detail: result.stderr.isEmpty ? nil : result.stderr
            )
        }
    }

    @discardableResult
    public func launch(
        bottle: BottleConfig,
        targetExecutable: URL,
        gameArguments: [String] = [],
        steamRootOverride: URL? = nil,
        streamOutput: Bool = true
    ) throws -> ProcessResult {
        if bottle.graphics == .d3dmetal && !GPTKImporter(paths: paths).isImported() {
            throw OrangesError.gptkNotImported
        }

        let global = bottleManager.loadGlobalConfig()
        let wineBinary = try resolveWineBinary(globalConfig: global)
        let rosemaryBinary: URL? = (bottle.runner == .rosemary)
            ? try resolveRosemaryBinary(globalConfig: global)
            : nil
        let steamRoot = steamRootOverride
            ?? global.steamRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? paths.defaultSteamRoot

        try initializePrefixIfNeeded(
            bottle: bottle,
            wineBinary: wineBinary,
            rosemaryBinary: rosemaryBinary,
            streamOutput: streamOutput
        )

        if bottle.steamAppID != nil && steamBridge.status(checkRunningProcess: false).isInstalled {
            try steamBridge.installIntoBottle(id: bottle.id)
        }

        let plan = try buildLaunchPlan(
            bottle: bottle,
            targetExecutable: targetExecutable,
            gameArguments: gameArguments,
            wineBinary: wineBinary,
            rosemaryBinary: rosemaryBinary,
            steamRoot: steamRoot
        )

        return try ProcessRunner.run(
            executable: plan.executable,
            arguments: plan.arguments,
            environment: plan.environment,
            currentDirectory: plan.currentDirectory,
            logFile: plan.logFile,
            streamOutput: streamOutput
        )
    }

    public func killBottle(id: String) throws {
        let global = bottleManager.loadGlobalConfig()
        let wineBinary = try resolveWineBinary(globalConfig: global)
        let wineserver = resolveWineserverBinary(nextTo: wineBinary)
        guard FileManager.default.isExecutableFile(atPath: wineserver.path) else {
            throw OrangesError.wineNotFound(searched: [wineserver.path])
        }

        let runner = bottleManager.loadBottle(id: id)?.runner ?? global.defaultRunner
        let rosemaryBinary: URL? = (runner == .rosemary)
            ? try resolveRosemaryBinary(globalConfig: global)
            : nil
        let (hostURL, args) = try wrapCommand(
            runner: runner,
            commandArgs: [wineserver.path, "-k"],
            rosemaryBinary: rosemaryBinary
        )

        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = paths.bottleDirectory(for: id).path

        _ = try ProcessRunner.run(
            executable: hostURL,
            arguments: args,
            environment: env,
            streamOutput: false
        )
    }

    private func wrapCommand(
        runner: HostRunner,
        commandArgs: [String],
        rosemaryBinary: URL?
    ) throws -> (URL, [String]) {
        switch runner {
        case .rosetta:
            return (URL(fileURLWithPath: "/usr/bin/arch"), ["-x86_64"] + commandArgs)
        case .rosemary:
            guard let rosemaryBinary else {
                throw OrangesError.rosemaryNotFound(expected: nil)
            }
            return (rosemaryBinary, ["--emulated"] + commandArgs)
        }
    }
}

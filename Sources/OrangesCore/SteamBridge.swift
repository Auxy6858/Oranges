import Foundation

public struct SteamBridgeMetadata: Codable, Sendable {
    public let protonCommit: String
    public let builtAt: Date
    public let artifacts: [String]

    public init(protonCommit: String, builtAt: Date = Date(), artifacts: [String]) {
        self.protonCommit = protonCommit
        self.builtAt = builtAt
        self.artifacts = artifacts
    }
}

public struct SteamBridgeStatus: Sendable, Equatable {
    public let nativeSteamDylib: URL?
    public let isNativeSteamRunning: Bool
    public let hasUnixModule: Bool
    public let hasWin64DLL: Bool
    public let hasWin32DLL: Bool
    public let steamHelperExe: URL?
    public let bridgeDirectory: URL

    public var isInstalled: Bool {
        hasUnixModule && (hasWin64DLL || hasWin32DLL)
    }

    public var isReady: Bool {
        isInstalled && nativeSteamDylib != nil
    }

    public var supports32Bit: Bool {
        hasUnixModule && hasWin32DLL
    }
}

public struct SteamBridge: Sendable {
    public let paths: OrangesPaths
    public let bundledBridgeDirectory: URL?

    public init(
        paths: OrangesPaths = OrangesPaths(),
        bundledBridgeDirectory: URL? = SteamBridge.defaultBundledBridgeDirectory()
    ) {
        self.paths = paths
        self.bundledBridgeDirectory = bundledBridgeDirectory
    }

    public static func defaultBundledBridgeDirectory() -> URL? {
        guard let arg0 = CommandLine.arguments.first, !arg0.isEmpty else { return nil }
        let executableURL = URL(fileURLWithPath: arg0).resolvingSymlinksInPath()
        let sibling = executableURL
            .deletingLastPathComponent()
            .appendingPathComponent("msteamclient", isDirectory: true)
        return FileManager.default.fileExists(atPath: sibling.path) ? sibling : nil
    }

    /// Returns the active bridge root: Application Support if installed there,
    /// otherwise the bundled `msteamclient/` sibling next to the `oranges` binary.
    public var activeBridgeDirectory: URL {
        if Self.hasCompiledBridge(in: paths.steamBridgeDirectory) {
            return paths.steamBridgeDirectory
        }
        if let bundled = bundledBridgeDirectory, Self.hasCompiledBridge(in: bundled) {
            return bundled
        }
        return paths.steamBridgeDirectory
    }

    public var activeWineDirectory: URL {
        activeBridgeDirectory.appendingPathComponent("wine", isDirectory: true)
    }

    public var unixModuleURL: URL {
        activeWineDirectory.appendingPathComponent("x86_64-unix/msteamclient.so", isDirectory: false)
    }

    public var win64DLLURL: URL {
        activeWineDirectory.appendingPathComponent("x86_64-windows/msteamclient.dll", isDirectory: false)
    }

    public var win32DLLURL: URL {
        activeWineDirectory.appendingPathComponent("i386-windows/msteamclient.dll", isDirectory: false)
    }

    public var steamHelperURL: URL {
        activeWineDirectory.appendingPathComponent("x86_64-windows/steam.exe", isDirectory: false)
    }

    /// Copies a release-bundled `msteamclient/` into Application Support on first run
    /// so the bridge remains available even if the `oranges` binary is later moved.
    public func installBundledBridgeIfNeeded() throws {
        guard !Self.hasCompiledBridge(in: paths.steamBridgeDirectory),
              let bundled = bundledBridgeDirectory,
              Self.hasCompiledBridge(in: bundled) else {
            return
        }

        let fm = FileManager.default
        try paths.ensureBaseDirectories()
        if fm.fileExists(atPath: paths.steamBridgeDirectory.path) {
            try fm.removeItem(at: paths.steamBridgeDirectory)
        }
        try fm.copyItem(at: bundled, to: paths.steamBridgeDirectory)
    }

    public func locateNativeSteamClientDylib() -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let override = ProcessInfo.processInfo.environment["ORANGES_STEAMCLIENT_DYLIB"], !override.isEmpty {
            candidates.append(override)
        }

        let home = fm.homeDirectoryForCurrentUser.path
        candidates.append(contentsOf: [
            "\(home)/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib",
            "/Applications/Steam.app/Contents/MacOS/steamclient.dylib",
        ])

        for path in candidates where fm.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public func isNativeSteamRunning() -> Bool {
        guard let result = try? ProcessRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/pgrep"),
            arguments: ["-x", "steam_osx"]
        ) else {
            return false
        }
        return result.exitCode == 0
    }

    public func status(checkRunningProcess: Bool = true) -> SteamBridgeStatus {
        let fm = FileManager.default
        return SteamBridgeStatus(
            nativeSteamDylib: locateNativeSteamClientDylib(),
            isNativeSteamRunning: checkRunningProcess ? isNativeSteamRunning() : false,
            hasUnixModule: fm.fileExists(atPath: unixModuleURL.path),
            hasWin64DLL: fm.fileExists(atPath: win64DLLURL.path),
            hasWin32DLL: fm.fileExists(atPath: win32DLLURL.path),
            steamHelperExe: fm.fileExists(atPath: steamHelperURL.path) ? steamHelperURL : nil,
            bridgeDirectory: activeBridgeDirectory
        )
    }

    public func loadMetadata() -> SteamBridgeMetadata? {
        let metaURL = activeBridgeDirectory.appendingPathComponent("bridge-meta.json", isDirectory: false)
        guard let data = try? Data(contentsOf: metaURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SteamBridgeMetadata.self, from: data)
    }

    /// Installs the bridge DLLs into a bottle's `system32` (64-bit) and `syswow64` (32-bit)
    /// directories so both 64-bit and 32-bit WoW64 games resolve `msteamclient.dll`.
    public func installIntoBottle(id bottleID: String) throws {
        try? installBundledBridgeIfNeeded()

        let fm = FileManager.default
        let driveC = paths.bottleDirectory(for: bottleID).appendingPathComponent("drive_c", isDirectory: true)
        guard fm.fileExists(atPath: driveC.path) else { return }

        if fm.fileExists(atPath: win64DLLURL.path) {
            let system32 = driveC.appendingPathComponent("windows/system32", isDirectory: true)
            try fm.createDirectory(at: system32, withIntermediateDirectories: true)
            try copyReplacing(from: win64DLLURL, to: system32.appendingPathComponent("msteamclient.dll"))
        }

        if fm.fileExists(atPath: win32DLLURL.path) {
            let syswow64 = driveC.appendingPathComponent("windows/syswow64", isDirectory: true)
            try fm.createDirectory(at: syswow64, withIntermediateDirectories: true)
            try copyReplacing(from: win32DLLURL, to: syswow64.appendingPathComponent("msteamclient.dll"))
        }
    }

    public func environmentVariables(
        appID: String,
        bottleID: String,
        steamRoot: URL,
        existingDLLPath: String?
    ) -> [String: String] {
        let nativeDylib = locateNativeSteamClientDylib()
        // Proton's macOS msteamclient loads `$STEAM_COMPAT_CLIENT_INSTALL_PATH/steamclient.dylib`.
        let clientInstallPath = nativeDylib?.deletingLastPathComponent().path ?? steamRoot.path

        var env: [String: String] = [
            "SteamAppId": appID,
            "SteamGameId": appID,
            "STEAM_COMPAT_CLIENT_INSTALL_PATH": clientInstallPath,
            "STEAM_COMPAT_DATA_PATH": paths.bottleDirectory(for: bottleID).path,
        ]

        if let nativeDylib {
            env["ORANGES_STEAMCLIENT_DYLIB"] = nativeDylib.path
            env["STEAM_CLIENT_DYLIB"] = nativeDylib.path
        }

        let bridgeWinePath = activeWineDirectory.path
        if let existingDLLPath, !existingDLLPath.isEmpty {
            env["WINEDLLPATH"] = "\(bridgeWinePath):\(existingDLLPath)"
        } else {
            env["WINEDLLPATH"] = bridgeWinePath
        }

        return env
    }

    private static func hasCompiledBridge(in root: URL) -> Bool {
        let fm = FileManager.default
        let wineDir = root.appendingPathComponent("wine", isDirectory: true)
        let unix = wineDir.appendingPathComponent("x86_64-unix/msteamclient.so").path
        let win64 = wineDir.appendingPathComponent("x86_64-windows/msteamclient.dll").path
        let win32 = wineDir.appendingPathComponent("i386-windows/msteamclient.dll").path
        return fm.fileExists(atPath: unix) && (fm.fileExists(atPath: win64) || fm.fileExists(atPath: win32))
    }

    private func copyReplacing(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
    }
}

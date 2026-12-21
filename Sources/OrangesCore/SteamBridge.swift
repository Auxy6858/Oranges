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

    public init(paths: OrangesPaths = OrangesPaths()) {
        self.paths = paths
    }

    public var unixModuleURL: URL {
        paths.steamBridgeWineDirectory
            .appendingPathComponent("x86_64-unix/lsteamclient.so", isDirectory: false)
    }

    public var win64DLLURL: URL {
        paths.steamBridgeWineDirectory
            .appendingPathComponent("x86_64-windows/lsteamclient.dll", isDirectory: false)
    }

    public var win32DLLURL: URL {
        paths.steamBridgeWineDirectory
            .appendingPathComponent("i386-windows/lsteamclient.dll", isDirectory: false)
    }

    public var steamHelperURL: URL {
        paths.steamBridgeWineDirectory
            .appendingPathComponent("x86_64-windows/steam.exe", isDirectory: false)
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
            steamHelperExe: fm.fileExists(atPath: steamHelperURL.path) ? steamHelperURL : nil
        )
    }

    public func loadMetadata() -> SteamBridgeMetadata? {
        guard let data = try? Data(contentsOf: paths.steamBridgeMetadataFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SteamBridgeMetadata.self, from: data)
    }

    /// Installs the bridge DLLs into a bottle's `system32` (64-bit) and `syswow64` (32-bit)
    /// directories so both 64-bit and 32-bit WoW64 games resolve `lsteamclient.dll`.
    public func installIntoBottle(id bottleID: String) throws {
        let fm = FileManager.default
        let driveC = paths.bottleDirectory(for: bottleID).appendingPathComponent("drive_c", isDirectory: true)
        guard fm.fileExists(atPath: driveC.path) else { return }

        if fm.fileExists(atPath: win64DLLURL.path) {
            let system32 = driveC.appendingPathComponent("windows/system32", isDirectory: true)
            try fm.createDirectory(at: system32, withIntermediateDirectories: true)
            try copyReplacing(from: win64DLLURL, to: system32.appendingPathComponent("lsteamclient.dll"))
        }

        if fm.fileExists(atPath: win32DLLURL.path) {
            let syswow64 = driveC.appendingPathComponent("windows/syswow64", isDirectory: true)
            try fm.createDirectory(at: syswow64, withIntermediateDirectories: true)
            try copyReplacing(from: win32DLLURL, to: syswow64.appendingPathComponent("lsteamclient.dll"))
        }
    }

    public func environmentVariables(
        appID: String,
        bottleID: String,
        steamRoot: URL,
        existingDLLPath: String?
    ) -> [String: String] {
        var env: [String: String] = [
            "SteamAppId": appID,
            "SteamGameId": appID,
            "STEAM_COMPAT_CLIENT_INSTALL_PATH": steamRoot.path,
            "STEAM_COMPAT_DATA_PATH": paths.bottleDirectory(for: bottleID).path,
        ]

        if let dylib = locateNativeSteamClientDylib() {
            env["ORANGES_STEAMCLIENT_DYLIB"] = dylib.path
            env["STEAM_CLIENT_DYLIB"] = dylib.path
        }

        let bridgeWinePath = paths.steamBridgeWineDirectory.path
        if let existingDLLPath, !existingDLLPath.isEmpty {
            env["WINEDLLPATH"] = "\(bridgeWinePath):\(existingDLLPath)"
        } else {
            env["WINEDLLPATH"] = bridgeWinePath
        }

        return env
    }

    private func copyReplacing(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
    }
}

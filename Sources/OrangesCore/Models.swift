import Foundation

public enum HostRunner: String, Codable, CaseIterable, Sendable {
    case rosetta
    case rosemary
}

public enum GraphicsBackend: String, Codable, CaseIterable, Sendable {
    case d3dmetal
    case dxmt
    case dxvk
    case wined3d
}

public enum SyncMode: String, Codable, CaseIterable, Sendable {
    case msync
    case esync
    case none
}

public struct GlobalConfig: Codable, Sendable {
    public var winePath: String?
    public var rosemaryPath: String?
    public var steamRoot: String?
    public var defaultRunner: HostRunner
    public var defaultGraphics: GraphicsBackend
    public var defaultSync: SyncMode

    public init(
        winePath: String? = nil,
        rosemaryPath: String? = nil,
        steamRoot: String? = nil,
        defaultRunner: HostRunner = .rosetta,
        defaultGraphics: GraphicsBackend = .dxmt,
        defaultSync: SyncMode = .msync
    ) {
        self.winePath = winePath
        self.rosemaryPath = rosemaryPath
        self.steamRoot = steamRoot
        self.defaultRunner = defaultRunner
        self.defaultGraphics = defaultGraphics
        self.defaultSync = defaultSync
    }
}

public struct BottleConfig: Codable, Sendable {
    public var id: String
    public var name: String
    public var steamAppID: String?
    public var executablePath: String?
    public var runner: HostRunner
    public var graphics: GraphicsBackend
    public var sync: SyncMode
    public var advertiseAVX2: Bool
    public var enableMetalFX: Bool
    public var enableMetal4: Bool
    public var metalHUD: Bool
    public var extraEnv: [String: String]
    public var createdAt: Date

    public init(
        id: String,
        name: String,
        steamAppID: String? = nil,
        executablePath: String? = nil,
        runner: HostRunner = .rosetta,
        graphics: GraphicsBackend = .dxmt,
        sync: SyncMode = .msync,
        advertiseAVX2: Bool = true,
        enableMetalFX: Bool = true,
        enableMetal4: Bool = false,
        metalHUD: Bool = false,
        extraEnv: [String: String] = [:],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.steamAppID = steamAppID
        self.executablePath = executablePath
        self.runner = runner
        self.graphics = graphics
        self.sync = sync
        self.advertiseAVX2 = advertiseAVX2
        self.enableMetalFX = enableMetalFX
        self.enableMetal4 = enableMetal4
        self.metalHUD = metalHUD
        self.extraEnv = extraEnv
        self.createdAt = createdAt
    }
}

public struct SteamGame: Codable, Sendable, Equatable {
    public let appID: String
    public let name: String
    public let installDirName: String
    public let libraryPath: URL

    public var installURL: URL {
        libraryPath
            .appendingPathComponent("steamapps/common", isDirectory: true)
            .appendingPathComponent(installDirName, isDirectory: true)
    }

    public var bottleID: String {
        "steam-\(appID)"
    }

    public init(appID: String, name: String, installDirName: String, libraryPath: URL) {
        self.appID = appID
        self.name = name
        self.installDirName = installDirName
        self.libraryPath = libraryPath
    }
}

public struct GPTKMetadata: Codable, Sendable {
    public let sourceName: String
    public let importedAt: Date
    public let externalFiles: [String]
    public let wineShims: [String]

    public init(sourceName: String, importedAt: Date = Date(), externalFiles: [String], wineShims: [String]) {
        self.sourceName = sourceName
        self.importedAt = importedAt
        self.externalFiles = externalFiles
        self.wineShims = wineShims
    }
}

public enum OrangesError: LocalizedError, Sendable {
    case wineNotFound(searched: [String])
    case rosemaryNotFound(expected: String?)
    case gptkNotImported
    case invalidGPTKSource(String)
    case steamGameNotFound(appID: String)
    case executableNotFound(String)
    case processFailed(command: String, exitCode: Int32, detail: String?)
    case mountFailed(path: String, detail: String)
    case invalidBottleID(String)

    public var errorDescription: String? {
        switch self {
        case .wineNotFound(let searched):
            return "Could not locate x86-64 wine64 binary. Set it with `oranges config --wine <path>`. Searched:\n  - " + searched.joined(separator: "\n  - ")
        case .rosemaryNotFound(let expected):
            let hint = expected.map { " (configured: \($0))" } ?? ""
            return "Could not locate `rosemary` binary\(hint). Install Rosemary or set it with `oranges config --rosemary <path>`."
        case .gptkNotImported:
            return "D3DMetal (GPTK) has not been imported yet. Download 'Evaluation environment for Windows games' from Apple Developer and run `oranges gptk import <path.dmg>`."
        case .invalidGPTKSource(let reason):
            return "Invalid GPTK / D3DMetal source: \(reason)"
        case .steamGameNotFound(let appID):
            return "Steam AppID \(appID) was not found in any configured Steam library."
        case .executableNotFound(let detail):
            return "Could not find a Windows executable: \(detail)"
        case .processFailed(let command, let exitCode, let detail):
            let suffix = detail.map { "\n\($0)" } ?? ""
            return "Command failed (\(exitCode)): \(command)\(suffix)"
        case .mountFailed(let path, let detail):
            return "Failed to mount DMG at \(path): \(detail)"
        case .invalidBottleID(let id):
            return "Invalid bottle ID: \(id)"
        }
    }
}

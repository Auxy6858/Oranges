import Foundation

public struct OrangesPaths: Sendable {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("Oranges", isDirectory: true)
        }
    }

    public var bottlesDirectory: URL {
        baseDirectory.appendingPathComponent("bottles", isDirectory: true)
    }

    public var enginesDirectory: URL {
        baseDirectory.appendingPathComponent("engines", isDirectory: true)
    }

    public var gptkDirectory: URL {
        baseDirectory.appendingPathComponent("gptk", isDirectory: true)
    }

    public var gptkExternalDirectory: URL {
        gptkDirectory.appendingPathComponent("external", isDirectory: true)
    }

    public var gptkWineDirectory: URL {
        gptkDirectory.appendingPathComponent("wine", isDirectory: true)
    }

    public var gptkMetadataFile: URL {
        gptkDirectory.appendingPathComponent("import-meta.json", isDirectory: false)
    }

    public var steamBridgeDirectory: URL {
        baseDirectory.appendingPathComponent("steam-bridge", isDirectory: true)
    }

    public var steamBridgeWineDirectory: URL {
        steamBridgeDirectory.appendingPathComponent("wine", isDirectory: true)
    }

    public var steamBridgeMetadataFile: URL {
        steamBridgeDirectory.appendingPathComponent("bridge-meta.json", isDirectory: false)
    }

    public var logsDirectory: URL {
        baseDirectory.appendingPathComponent("logs", isDirectory: true)
    }

    public var globalConfigFile: URL {
        baseDirectory.appendingPathComponent("config.json", isDirectory: false)
    }

    public var defaultSteamRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
    }

    public func bottleDirectory(for id: String) -> URL {
        bottlesDirectory.appendingPathComponent(id, isDirectory: true)
    }

    public func bottleConfigFile(for id: String) -> URL {
        bottleDirectory(for: id).appendingPathComponent("oranges.json", isDirectory: false)
    }

    public func logFile(for bottleID: String) -> URL {
        logsDirectory.appendingPathComponent("\(bottleID).log", isDirectory: false)
    }

    public func ensureBaseDirectories() throws {
        let fm = FileManager.default
        let directories = [
            baseDirectory,
            bottlesDirectory,
            enginesDirectory,
            gptkDirectory,
            steamBridgeDirectory,
            logsDirectory,
        ]
        for dir in directories {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

import Foundation

public struct GPTKImporter: Sendable {
    public let paths: OrangesPaths

    public init(paths: OrangesPaths = OrangesPaths()) {
        self.paths = paths
    }

    public func isImported() -> Bool {
        let fm = FileManager.default
        let framework = paths.gptkExternalDirectory.appendingPathComponent("D3DMetal.framework")
        let shared = paths.gptkExternalDirectory.appendingPathComponent("libd3dshared.dylib")
        return fm.fileExists(atPath: framework.path) && fm.fileExists(atPath: shared.path)
    }

    public func loadMetadata() -> GPTKMetadata? {
        guard let data = try? Data(contentsOf: paths.gptkMetadataFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(GPTKMetadata.self, from: data)
    }

    @discardableResult
    public func importPayload(from source: URL) throws -> GPTKMetadata {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else {
            throw OrangesError.invalidGPTKSource("Path does not exist: \(source.path)")
        }

        let mountedVolume: URL?
        let rootURL: URL
        if source.pathExtension.lowercased() == "dmg" {
            let mounted = try mountDMG(at: source)
            mountedVolume = mounted
            rootURL = mounted
        } else {
            mountedVolume = nil
            rootURL = source
        }

        defer {
            if let mountedVolume {
                unmountDMG(at: mountedVolume)
            }
        }

        let redistLib = rootURL.appendingPathComponent("redist/lib", isDirectory: true)
        let srcExternal = redistLib.appendingPathComponent("external", isDirectory: true)
        let srcWine = redistLib.appendingPathComponent("wine", isDirectory: true)

        let srcFramework = srcExternal.appendingPathComponent("D3DMetal.framework")
        let srcShared = srcExternal.appendingPathComponent("libd3dshared.dylib")

        guard fm.fileExists(atPath: srcFramework.path),
              fm.fileExists(atPath: srcShared.path),
              fm.fileExists(atPath: srcWine.path) else {
            throw OrangesError.invalidGPTKSource(
                "Expected redist/lib/external/D3DMetal.framework, libd3dshared.dylib, and redist/lib/wine inside \(rootURL.path)."
            )
        }

        try paths.ensureBaseDirectories()

        try rotateBackup(for: paths.gptkExternalDirectory)
        try rotateBackup(for: paths.gptkWineDirectory)

        // Preserve symlinks, framework bundles, and code signatures with ditto.
        try dittoCopy(from: srcExternal, to: paths.gptkExternalDirectory)
        try dittoCopy(from: srcWine, to: paths.gptkWineDirectory)

        let externalFiles = (try? fm.contentsOfDirectory(atPath: paths.gptkExternalDirectory.path))?.sorted() ?? []
        let wineShims = Self.collectShimNames(under: paths.gptkWineDirectory)

        let metadata = GPTKMetadata(
            sourceName: rootURL.lastPathComponent,
            importedAt: Date(),
            externalFiles: externalFiles,
            wineShims: wineShims
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(metadata).write(to: paths.gptkMetadataFile, options: .atomic)

        return metadata
    }

    public func installIntoBottleOrEngine(targetLibDirectory: URL) throws {
        guard isImported() else {
            throw OrangesError.gptkNotImported
        }
        let targetExternal = targetLibDirectory.appendingPathComponent("external", isDirectory: true)
        let targetWine = targetLibDirectory.appendingPathComponent("wine", isDirectory: true)

        try dittoCopy(from: paths.gptkExternalDirectory, to: targetExternal)
        try dittoCopy(from: paths.gptkWineDirectory, to: targetWine)
    }

    private func mountDMG(at dmgURL: URL) throws -> URL {
        let result = try ProcessRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/hdiutil"),
            arguments: ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path]
        )
        guard result.exitCode == 0 else {
            throw OrangesError.mountFailed(path: dmgURL.path, detail: result.stderr)
        }
        guard let data = result.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw OrangesError.mountFailed(path: dmgURL.path, detail: "Could not parse hdiutil plist output.")
        }
        for entity in entities {
            if let mountPoint = entity["mount-point"] as? String {
                return URL(fileURLWithPath: mountPoint, isDirectory: true)
            }
        }
        throw OrangesError.mountFailed(path: dmgURL.path, detail: "No mount-point found in DMG.")
    }

    private func unmountDMG(at mountURL: URL) {
        _ = try? ProcessRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/hdiutil"),
            arguments: ["detach", mountURL.path, "-quiet"]
        )
    }

    private func rotateBackup(for url: URL) throws {
        let fm = FileManager.default
        let backup = URL(fileURLWithPath: url.path + ".old")
        if fm.fileExists(atPath: backup.path) {
            try fm.removeItem(at: backup)
        }
        if fm.fileExists(atPath: url.path) {
            try fm.moveItem(at: url, to: backup)
        }
    }

    private func dittoCopy(from source: URL, to destination: URL) throws {
        let result = try ProcessRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: [source.path, destination.path]
        )
        guard result.exitCode == 0 else {
            throw OrangesError.processFailed(
                command: "ditto \(source.path) \(destination.path)",
                exitCode: result.exitCode,
                detail: result.stderr
            )
        }
    }

    private static func collectShimNames(under wineDir: URL) -> [String] {
        let fm = FileManager.default
        let prefix = wineDir.path.hasSuffix("/") ? wineDir.path : wineDir.path + "/"
        guard let enumerator = fm.enumerator(
            at: wineDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var names: [String] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if (ext == "dll" || ext == "so"), fileURL.path.hasPrefix(prefix) {
                names.append(String(fileURL.path.dropFirst(prefix.count)))
            }
        }
        return names.sorted()
    }
}

import Foundation

public struct SteamLibrary: Sendable {
    public let steamRoot: URL

    private static let ignoredToolAppIDs: Set<String> = [
        "228980", // Steamworks Common Redistributables
    ]

    private static let ignoredExecutableSubstrings: [String] = [
        "unins", "vcredist", "dxsetup", "dotnet", "crashhandler",
        "crashreport", "easyanticheat", "battleye", "redist", "_commonredist",
        "unitycrashhandler",
    ]

    public init(steamRoot: URL) {
        self.steamRoot = steamRoot
    }

    public func libraryFolders() -> [URL] {
        var roots: [URL] = [steamRoot]
        let vdfURL = steamRoot.appendingPathComponent("steamapps/libraryfolders.vdf", isDirectory: false)

        guard let content = try? String(contentsOf: vdfURL, encoding: .utf8),
              let folders = VDFParser.value(forKey: "libraryfolders", in: VDFParser.parse(content))?.objectValue else {
            return roots
        }

        for (_, value) in folders.sorted(by: { $0.key < $1.key }) {
            guard let pathString = value["path"]?.stringValue ?? value.stringValue else { continue }
            let url = URL(fileURLWithPath: pathString, isDirectory: true)
            if !roots.contains(url) {
                roots.append(url)
            }
        }
        return roots
    }

    public func listGames() -> [SteamGame] {
        let fm = FileManager.default
        var gamesByID: [String: SteamGame] = [:]

        for library in libraryFolders() {
            let steamapps = library.appendingPathComponent("steamapps", isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(
                at: steamapps,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for item in items {
                let name = item.lastPathComponent
                guard name.hasPrefix("appmanifest_"), name.hasSuffix(".acf") else { continue }
                guard let content = try? String(contentsOf: item, encoding: .utf8),
                      let stateValue = VDFParser.value(forKey: "AppState", in: VDFParser.parse(content)),
                      let appID = stateValue["appid"]?.stringValue,
                      let gameName = stateValue["name"]?.stringValue,
                      let installDir = stateValue["installdir"]?.stringValue else {
                    continue
                }

                gamesByID[appID] = SteamGame(
                    appID: appID,
                    name: gameName,
                    installDirName: installDir,
                    libraryPath: library
                )
            }
        }

        return gamesByID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public func listDownloadedWindowsGames() -> [SteamGame] {
        let fm = FileManager.default
        return listGames().filter { game in
            guard !Self.ignoredToolAppIDs.contains(game.appID) else { return false }
            guard fm.fileExists(atPath: game.installURL.path) else { return false }
            return !candidateExecutables(in: game).isEmpty
        }
    }

    public func findGame(appID: String) -> SteamGame? {
        listGames().first { $0.appID == appID }
    }

    public func candidateExecutables(in game: SteamGame) -> [URL] {
        let fm = FileManager.default
        let root = game.installURL
        let rootDepth = root.pathComponents.count

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var candidates: [(url: URL, nearRoot: Bool, size: Int64)] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "exe" else { continue }
            let lower = fileURL.path.lowercased()
            if Self.ignoredExecutableSubstrings.contains(where: { lower.contains($0) }) {
                continue
            }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }

            let relativeDepth = fileURL.pathComponents.count - rootDepth
            let size = Int64(values?.fileSize ?? 0)
            candidates.append((url: fileURL, nearRoot: relativeDepth <= 2, size: size))
        }

        // Strict weak ordering: executables within 2 levels of root (e.g. Binaries/MirrorsEdge.exe)
        // come first, then larger binaries before smaller launchers/helpers.
        return candidates
            .sorted { lhs, rhs in
                if lhs.nearRoot != rhs.nearRoot {
                    return lhs.nearRoot
                }
                if lhs.size != rhs.size {
                    return lhs.size > rhs.size
                }
                return lhs.url.path < rhs.url.path
            }
            .map(\.url)
    }
}

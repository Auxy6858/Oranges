import Foundation
import XCTest
@testable import OrangesCore

final class OrangesCoreTests: XCTestCase {
    func testVDFParserReadsLibraryFoldersAndAppManifest() {
        let libraryVDF = """
        "libraryfolders"
        {
            "0"
            {
                "path"  "/Users/demo/Library/Application Support/Steam"
                "label" ""
            }
            "1"
            {
                "path"  "/Volumes/Games/SteamLibrary"
            }
        }
        """
        let parsed = VDFParser.parse(libraryVDF)
        let folders = parsed["libraryfolders"]?.objectValue
        XCTAssertEqual(folders?["0"]?["path"]?.stringValue, "/Users/demo/Library/Application Support/Steam")
        XCTAssertEqual(folders?["1"]?["path"]?.stringValue, "/Volumes/Games/SteamLibrary")

        let acf = """
        "AppState"
        {
            "appid"      "17410"
            "name"       "Mirror's Edge"
            "installdir" "Mirrors Edge"
        }
        """
        let state = VDFParser.parse(acf)["AppState"]?.objectValue
        XCTAssertEqual(state?["appid"]?.stringValue, "17410")
        XCTAssertEqual(state?["name"]?.stringValue, "Mirror's Edge")
        XCTAssertEqual(state?["installdir"]?.stringValue, "Mirrors Edge")
    }

    func testMirrorsEdgeBottleDefaultsToDXVKAndPersistsOverrides() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrangesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = OrangesPaths(baseDirectory: tempRoot)
        let manager = BottleManager(paths: paths)
        let mirrorsEdge = SteamGame(
            appID: "17410",
            name: "Mirror's Edge",
            installDirName: "Mirrors Edge",
            libraryPath: tempRoot
        )

        let first = try manager.ensureBottle(for: mirrorsEdge)
        XCTAssertTrue(first.created)
        XCTAssertEqual(first.config.id, "steam-17410")
        XCTAssertEqual(first.config.graphics, .dxvk)
        XCTAssertFalse(first.config.enableMetalFX)
        XCTAssertEqual(first.config.runner, .rosetta)

        let second = try manager.ensureBottle(for: mirrorsEdge, overrideRunner: .rosemary)
        XCTAssertFalse(second.created)
        XCTAssertEqual(second.config.runner, .rosemary)

        try manager.deleteBottle(id: mirrorsEdge.bottleID)
        XCTAssertFalse(manager.bottleExists(id: mirrorsEdge.bottleID))
    }

    func testBuildLaunchPlanUsesSteamBridgeWhenInstalled() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrangesBridgeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = OrangesPaths(baseDirectory: tempRoot)
        let fm = FileManager.default
        let unixDir = paths.steamBridgeWineDirectory.appendingPathComponent("x86_64-unix", isDirectory: true)
        let win64Dir = paths.steamBridgeWineDirectory.appendingPathComponent("x86_64-windows", isDirectory: true)
        let win32Dir = paths.steamBridgeWineDirectory.appendingPathComponent("i386-windows", isDirectory: true)
        try fm.createDirectory(at: unixDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: win64Dir, withIntermediateDirectories: true)
        try fm.createDirectory(at: win32Dir, withIntermediateDirectories: true)

        fm.createFile(atPath: unixDir.appendingPathComponent("lsteamclient.so").path, contents: Data())
        fm.createFile(atPath: win64Dir.appendingPathComponent("lsteamclient.dll").path, contents: Data())
        fm.createFile(atPath: win32Dir.appendingPathComponent("lsteamclient.dll").path, contents: Data())
        let helperURL = win64Dir.appendingPathComponent("steam.exe")
        fm.createFile(atPath: helperURL.path, contents: Data())

        let launcher = GameLauncher(paths: paths)
        let wine = URL(fileURLWithPath: "/usr/local/bin/wine64")
        let gameExe = URL(fileURLWithPath: "/Games/Mirrors Edge/Binaries/MirrorsEdge.exe")
        let bottle = BottleConfig(
            id: "steam-17410",
            name: "Mirror's Edge",
            steamAppID: "17410",
            runner: .rosetta,
            graphics: .dxvk,
            sync: .msync,
            enableMetalFX: false
        )

        let plan = try launcher.buildLaunchPlan(
            bottle: bottle,
            targetExecutable: gameExe,
            wineBinary: wine,
            steamRoot: tempRoot,
            baseEnvironment: [:]
        )

        XCTAssertTrue(plan.usesSteamBridge)
        XCTAssertEqual(plan.executable.path, "/usr/bin/arch")
        XCTAssertEqual(plan.arguments, ["-x86_64", wine.path, helperURL.path, gameExe.path])
        XCTAssertEqual(plan.environment["SteamAppId"], "17410")
        XCTAssertEqual(plan.environment["SteamGameId"], "17410")
        XCTAssertEqual(plan.environment["WINEDLLPATH"], paths.steamBridgeWineDirectory.path)
        XCTAssertEqual(plan.environment["WINEDLLOVERRIDES"], "d3d9,d3d10core,d3d11,dxgi=n,b;lsteamclient=b")
    }

    func testBuildLaunchPlanSupportsRosettaAndRosemary() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrangesPlanTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = OrangesPaths(baseDirectory: tempRoot)
        let launcher = GameLauncher(paths: paths)
        let wine = URL(fileURLWithPath: "/usr/local/bin/wine64")
        let rosemary = URL(fileURLWithPath: "/opt/homebrew/bin/rosemary")
        let gameExe = URL(fileURLWithPath: "/Games/Demo/game.exe")

        let rosettaBottle = BottleConfig(
            id: "app-demo",
            name: "Demo",
            runner: .rosetta,
            graphics: .dxmt,
            sync: .msync,
            advertiseAVX2: true,
            enableMetalFX: true,
            metalHUD: true
        )
        let rosettaPlan = try launcher.buildLaunchPlan(
            bottle: rosettaBottle,
            targetExecutable: gameExe,
            gameArguments: ["-dx11"],
            wineBinary: wine,
            baseEnvironment: [:]
        )
        XCTAssertFalse(rosettaPlan.usesSteamBridge)
        XCTAssertEqual(rosettaPlan.executable.path, "/usr/bin/arch")
        XCTAssertEqual(rosettaPlan.arguments, ["-x86_64", wine.path, gameExe.path, "-dx11"])
        XCTAssertEqual(rosettaPlan.environment["WINEMSYNC"], "1")
        XCTAssertEqual(rosettaPlan.environment["ROSETTA_ADVERTISE_AVX"], "1")
        XCTAssertEqual(rosettaPlan.environment["DXMT_ENABLE_NVEXT"], "1")
        XCTAssertEqual(rosettaPlan.environment["MTL_HUD_ENABLED"], "1")

        let rosemaryBottle = BottleConfig(
            id: "app-demo2",
            name: "Demo2",
            runner: .rosemary,
            graphics: .d3dmetal,
            sync: .msync,
            enableMetalFX: true,
            enableMetal4: true
        )
        let rosemaryPlan = try launcher.buildLaunchPlan(
            bottle: rosemaryBottle,
            targetExecutable: gameExe,
            wineBinary: wine,
            rosemaryBinary: rosemary,
            baseEnvironment: [:]
        )
        XCTAssertEqual(rosemaryPlan.executable.path, rosemary.path)
        XCTAssertEqual(rosemaryPlan.arguments, ["--emulated", wine.path, gameExe.path])
        XCTAssertNil(rosemaryPlan.environment["ROSETTA_ADVERTISE_AVX"])
        XCTAssertEqual(rosemaryPlan.environment["D3DM_ENABLE_METALFX"], "1")
        XCTAssertEqual(rosemaryPlan.environment["D3DM_MTL4"], "1")
    }

    func testSlugify() {
        XCTAssertEqual(BottleManager.slugify("My Cool Game! (v2)"), "my-cool-game-v2")
    }

    func testInputPathParserHandlesDragAndDropEscaping() {
        let escaped = "/Users/me/Downloads/Evaluation\\ environment\\ for\\ Windows\\ games\\ 4.0.dmg "
        XCTAssertEqual(
            InputPathParser.normalize(escaped),
            "/Users/me/Downloads/Evaluation environment for Windows games 4.0.dmg"
        )

        let singleQuoted = "'/Users/me/Downloads/Game Porting Toolkit'\\''s.dmg'"
        XCTAssertEqual(
            InputPathParser.normalize(singleQuoted),
            "/Users/me/Downloads/Game Porting Toolkit's.dmg"
        )

        let doubleQuoted = "\"/Users/me/Downloads/Evaluation environment 4.0.dmg\""
        XCTAssertEqual(
            InputPathParser.normalize(doubleQuoted),
            "/Users/me/Downloads/Evaluation environment 4.0.dmg"
        )

        XCTAssertEqual(InputPathParser.normalize("   \n "), "")
    }

    func testCombinedD3DMetalAndSteamBridgeDLLPath() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrangesCombinedTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = OrangesPaths(baseDirectory: tempRoot)
        let fm = FileManager.default

        try fm.createDirectory(at: paths.gptkExternalDirectory.appendingPathComponent("D3DMetal.framework"), withIntermediateDirectories: true)
        fm.createFile(atPath: paths.gptkExternalDirectory.appendingPathComponent("libd3dshared.dylib").path, contents: Data())
        try fm.createDirectory(at: paths.gptkWineDirectory, withIntermediateDirectories: true)

        let unixDir = paths.steamBridgeWineDirectory.appendingPathComponent("x86_64-unix", isDirectory: true)
        let win64Dir = paths.steamBridgeWineDirectory.appendingPathComponent("x86_64-windows", isDirectory: true)
        try fm.createDirectory(at: unixDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: win64Dir, withIntermediateDirectories: true)
        fm.createFile(atPath: unixDir.appendingPathComponent("lsteamclient.so").path, contents: Data())
        fm.createFile(atPath: win64Dir.appendingPathComponent("lsteamclient.dll").path, contents: Data())

        let launcher = GameLauncher(paths: paths)
        let bottle = BottleConfig(
            id: "steam-1091500",
            name: "Cyberpunk 2077",
            steamAppID: "1091500",
            runner: .rosetta,
            graphics: .d3dmetal,
            sync: .msync,
            enableMetalFX: true
        )

        let plan = try launcher.buildLaunchPlan(
            bottle: bottle,
            targetExecutable: URL(fileURLWithPath: "/Games/CP2077/Cyberpunk2077.exe"),
            wineBinary: URL(fileURLWithPath: "/usr/local/bin/wine64"),
            steamRoot: tempRoot,
            baseEnvironment: ["WINEDLLPATH": "/custom/dlls"]
        )

        XCTAssertEqual(
            plan.environment["WINEDLLPATH"],
            "\(paths.gptkWineDirectory.path):\(paths.steamBridgeWineDirectory.path):/custom/dlls"
        )
        XCTAssertEqual(
            plan.environment["WINEDLLOVERRIDES"],
            "nvngx=b;d3d10core,d3d11,d3d12,dxgi=b;lsteamclient=b"
        )
    }

    func testVDFCaseInsensitiveLookup() {
        let vdf = """
        "LibraryFolders"
        {
            "0"
            {
                "PATH" "/Volumes/FastSSD/Steam"
            }
        }
        """
        let parsed = VDFParser.parse(vdf)
        let folders = VDFParser.value(forKey: "libraryfolders", in: parsed)
        XCTAssertEqual(folders?["0"]?["path"]?.stringValue, "/Volumes/FastSSD/Steam")
    }

    func testBundledSteamBridgeAutoDiscoveryAndSeeding() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrangesBundledBridgeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appSupportRoot = tempRoot.appendingPathComponent("app-support", isDirectory: true)
        let bundledRoot = tempRoot.appendingPathComponent("release-bundle/steam-bridge", isDirectory: true)
        let fm = FileManager.default

        let unixDir = bundledRoot.appendingPathComponent("wine/x86_64-unix", isDirectory: true)
        let win64Dir = bundledRoot.appendingPathComponent("wine/x86_64-windows", isDirectory: true)
        try fm.createDirectory(at: unixDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: win64Dir, withIntermediateDirectories: true)
        fm.createFile(atPath: unixDir.appendingPathComponent("lsteamclient.so").path, contents: Data([1, 2]))
        fm.createFile(atPath: win64Dir.appendingPathComponent("lsteamclient.dll").path, contents: Data([3, 4]))

        let paths = OrangesPaths(baseDirectory: appSupportRoot)
        let bridge = SteamBridge(paths: paths, bundledBridgeDirectory: bundledRoot)

        XCTAssertEqual(bridge.activeBridgeDirectory, bundledRoot)
        XCTAssertTrue(bridge.status(checkRunningProcess: false).isInstalled)

        try bridge.installBundledBridgeIfNeeded()
        XCTAssertEqual(bridge.activeBridgeDirectory, paths.steamBridgeDirectory)
        XCTAssertTrue(fm.fileExists(atPath: paths.steamBridgeWineDirectory.appendingPathComponent("x86_64-unix/lsteamclient.so").path))
    }
}

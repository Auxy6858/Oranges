# Oranges

A native Swift CLI for running Windows games on Apple Silicon Macs using **x86-64 Wine** hosted by **Rosetta 2** (default) or **Rosemary** (experimental), with automatic per-game Steam bottle management, a guided drag-and-drop **GPTK / D3DMetal** DMG importer, and a macOS **`lsteamclient` Steam bridge** for Steam-DRM games (including 32-bit titles like *Mirror's Edge*).

Built with a reusable `OrangesCore` library module so the same backend can later power a SwiftUI app.

## Features

- **Interactive Terminal Dashboard:** Running `oranges` with no arguments opens an arrow-key (`↑`/`↓`) navigable dashboard listing downloaded Windows Steam games, live status badges (Wine, Runner, Graphics, D3DMetal, Steam Bridge), and quick toggles (`r` for runner, `g` for graphics).
- **Seamless per-game Steam bottles:** Every Steam AppID automatically gets its own isolated prefix at `~/Library/Application Support/Oranges/bottles/steam-<appID>/` (initialized with `wineboot --init` on first launch). Known DirectX 9 titles like *Mirror's Edge* (`17410`) default automatically to `dxvk`.
- **Dual x86-64 host runners:**
  - `rosetta` (default): `arch -x86_64 <wine64> <game.exe>` with `ROSETTA_ADVERTISE_AVX=1`.
  - `rosemary` (experimental): `<rosemary> --emulated <wine64> <game.exe>` as a Rosetta-free escape hatch for x86-64-only libraries like `D3DMetal`.
- **macOS `lsteamclient` Steam Bridge:** Bridges Windows games directly to your already-running native macOS Steam client (`steamclient.dylib`) via `lsteamclient.dll` (64-bit & 32-bit WoW64), `lsteamclient.so`, and an in-prefix `steam.exe` helper—without patching `/Applications/Steam.app`.
- **Guided drag-and-drop GPTK / D3DMetal importer:** Selecting **Import GPTK / D3DMetal** from the dashboard directs you to Apple's download page (`https://developer.apple.com/games/game-porting-toolkit/`), lets you drag and drop the `.dmg` straight into Terminal, mounts it read-only with `hdiutil`, backs up previous payloads to `.old`, and extracts both `redist/lib/external` and `redist/lib/wine` together with `ditto`.

## Building on macOS

Requires macOS 13+ and Swift 5.9+ (Xcode Command Line Tools):

```bash
cd Oranges
swift build -c release
swift test
```

The compiled CLI binary is located at `.build/release/oranges`.

## GitHub Releases & CI

- Every push to `main` runs `.github/workflows/ci.yml` (`swift test` and `swift build -c release --arch arm64` on `macos-latest`).
- Pushing a version tag (e.g. `git tag v0.1.0 && git push origin v0.1.0`) or manually triggering **Release** in GitHub Actions builds and uploads `oranges-macos-arm64`, `oranges-<tag>-macos-arm64.tar.gz`, and `SHA256SUMS.txt` to **GitHub Releases**.

## Setting Up the Steam Bridge (for Steam-DRM Games like Mirror's Edge)

1. Install the build tools on your Mac:
   ```bash
   brew install mingw-w64 git python3
   ```
2. Build `steam.exe` and `lsteamclient` (64-bit + 32-bit) against your Wine source tree:
   ```bash
   WINE_SRC=/path/to/wine-source ./scripts/build-steam-bridge.sh
   ```
3. Verify the bridge and make sure native macOS Steam is open and signed in:
   ```bash
   oranges bridge status
   ```
4. Launch *Mirror's Edge* (AppID `17410`) directly from the dashboard or CLI:
   ```bash
   oranges run 17410
   ```
   *(Tip: Turn off hardware PhysX in Mirror's Edge's in-game video settings on Apple Silicon.)*

## Quick Start

```bash
# Open the interactive dashboard (default command)
oranges

# List downloaded Windows Steam games
oranges steam list

# Import Apple's GPTK / D3DMetal DMG (free Apple Account required)
oranges gptk import ~/Downloads/Evaluation_environment_for_Windows_games_*.dmg
oranges gptk status

# Check macOS Steam bridge status
oranges bridge status

# Preview the launch command and env vars for a Steam game without executing
oranges run 17410 --dry-run

# Launch using experimental Rosemary instead of Rosetta 2
oranges run 17410 --runner rosemary

# Run a standalone Windows executable
oranges run ~/Downloads/MyGame.exe --graphics dxmt

# Stop a hanging game or reset its automatic bottle
oranges kill 17410
oranges steam reset 17410
```

## Configuration

```bash
oranges config --wine /usr/local/bin/wine64 --rosemary /opt/homebrew/bin/rosemary
oranges config --runner rosetta --graphics dxmt --sync msync
oranges config
```

Logs are written to `~/Library/Application Support/Oranges/logs/<bottleID>.log`.

## Project Layout

- `Sources/OrangesCore/` — Reusable Swift library:
  - `Paths.swift` — Application Support layout
  - `Models.swift` — Core enums, config models, and `OrangesError`
  - `VDFParser.swift` — Valve KeyValues/VDF parser
  - `SteamLibrary.swift` — Steam library, Windows game, and executable discovery
  - `SteamBridge.swift` — Native macOS `steamclient.dylib` detection, `lsteamclient` staging, and env setup
  - `BottleManager.swift` — Automatic per-game bottle provisioning and persistence
  - `GPTKImporter.swift` — User-provided GPTK DMG mounting and matched `external/` + `wine/` import
  - `GameLauncher.swift` — Rosetta 2 / Rosemary launch planner, prefix init, and `wineserver -k`
  - `ProcessRunner.swift` — Thread-safe subprocess execution with log teeing
  - `InputPathParser.swift` — Drag-and-drop terminal path normalizer
- `Sources/oranges/` — `swift-argument-parser` CLI and interactive terminal dashboard
- `scripts/` — `build-steam-bridge.sh` and `steam-bridge/steam_helper.c`
- `Tests/OrangesCoreTests/` — Unit tests

## Licensing Note

Oranges only orchestrates user-installed tools. You are responsible for complying with Apple's *Evaluation environment for Windows games* license when importing `D3DMetal`, Valve's BSD-3 license for Proton's `lsteamclient`, and LGPL/open-source licenses for Wine, DXMT, DXVK, MoltenVK, and Rosemary.

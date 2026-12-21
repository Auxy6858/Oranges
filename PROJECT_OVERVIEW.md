# Oranges — Project Overview

**Oranges** is a native Swift CLI (backed by a reusable Swift library, `OrangesCore`) for launching Windows games on Apple Silicon Macs using **x86-64 Wine** hosted by either **Rosetta 2** (default) or **Rosemary** (experimental).

It is designed around four core goals:
1. **Zero-friction Steam game launching** with automatic, isolated per-game Wine bottles (`steam-<appID>`).
2. **Interactive terminal UX** on launch (`↑`/`↓` game selection, live status badges, quick toggles, and guided drag-and-drop GPTK import).
3. **Clean legal boundaries** — Apple's proprietary `D3DMetal` (Game Porting Toolkit) is never bundled or mirrored; users import their own DMG directly from Apple Developer.
4. **Native macOS Steamworks bridging** via a macOS-adapted `msteamclient` + `steam.exe` helper so Steam-DRM games (including 32-bit DX9 titles like *Mirror's Edge*) authenticate against the already-running native macOS Steam client without patching `/Applications/Steam.app`.

---

## 1. System Architecture

```text
┌──────────────────────────────────────────────────────────────────────┐
│  oranges CLI  (Sources/oranges/)                                     │
│  • Interactive Dashboard (default): ↑/↓ games, r/g toggles, GPTK DnD │
│  • Subcommands: run, steam, gptk, bridge, config, kill               │
├──────────────────────────────────────────────────────────────────────┤
│  OrangesCore Library  (Sources/OrangesCore/)                         │
│  • SteamLibrary + VDFParser  — Discovers Steam libraries & .exe      │
│  • BottleManager             — Automatic per-game prefix configs     │
│  • GPTKImporter              — User DMG mount + matched D3DMetal     │
│  • SteamBridge               — Native steamclient.dylib & lsteam     │
│  • GameLauncher              — Rosetta 2 / Rosemary plan & launch    │
│  • ProcessRunner             — Thread-safe subprocess + log teeing   │
│  • InputPathParser           — Drag-and-drop shell path normalizer   │
├──────────────────────────────────────────────────────────────────────┤
│  Runtime Data  (~/Library/Application Support/Oranges/)              │
│  • config.json               — Global defaults                       │
│  • bottles/steam-<appID>/    — Isolated WINEPREFIX + oranges.json    │
│  • gptk/{external,wine}/     — User-imported D3DMetal payload        │
│  • msteamclient/wine/        — Built msteamclient + steam.exe        │
│  • logs/<bottleID>.log       — Per-bottle stdout/stderr logs         │
└──────────────────────────────────────────────────────────────────────┘
```

Because all business logic lives in `OrangesCore` with `Sendable` models and zero UI dependencies, a future SwiftUI frontend can import `OrangesCore` directly without rewriting the backend.

---

## 2. Runtime Execution Stack

When launching a Windows Steam game:

```text
oranges (native ARM64 Swift CLI)
  │
  ├── Host Runner
  │     ├── rosetta  → /usr/bin/arch -x86_64 <wine64> ...
  │     └── rosemary → <rosemary> --emulated <wine64> ...   (experimental)
  │
  ├── x86-64 Wine + MSync (or ESync)
  │     ├── WINEPREFIX = ~/Library/Application Support/Oranges/bottles/steam-<appID>
  │     ├── WINEDLLPATH = <gptk/wine>:<msteamclient/wine>:<existing>
  │     └── WINEDLLOVERRIDES = graphics shims + msteamclient=b
  │
  ├── Steamworks Bridge (when built)
  │     └── steam.exe helper → sets HKCU\Software\Valve\Steam\ActiveProcess
  │           → game loads msteamclient.dll (32-bit syswow64 or 64-bit system32)
  │           → thunks to msteamclient.so → dlopen(native steamclient.dylib)
  │           → talks to running native macOS Steam client
  │
  └── Graphics Backend
        ├── d3dmetal — Apple GPTK D3D11/12 → Metal (+ MetalFX DLSS, optional Metal 4)
        ├── dxmt     — Open-source D3D10/11 → Metal (+ MetalFX DLSS)
        ├── dxvk     — D3D9/10/11 → Vulkan → MoltenVK/KosmicKrisp (default for DX9)
        └── wined3d  — Wine OpenGL fallback
```

---

## 3. Repository & Module Map

### Package Manifest
- `Package.swift` — Swift 5.9+ package (macOS 13+) defining the `OrangesCore` library, `oranges` executable (using `swift-argument-parser`), and `OrangesCoreTests` test target.

### `Sources/OrangesCore/`
| File | Responsibility |
| :--- | :--- |
| `Paths.swift` | Central Application Support directory layout (`bottles/`, `engines/`, `gptk/`, `msteamclient/`, `logs/`, `config.json`) and Steam root default. |
| `Models.swift` | Core enums (`HostRunner`, `GraphicsBackend`, `SyncMode`), serializable configs (`GlobalConfig`, `BottleConfig`), `SteamGame`, `GPTKMetadata`, and `OrangesError`. |
| `VDFParser.swift` | Zero-dependency Valve KeyValues/VDF tokenizer and parser with case-insensitive key lookup for Steam manifests. |
| `SteamLibrary.swift` | Parses `libraryfolders.vdf` and `appmanifest_*.acf`, filters out non-Windows installs and Steamworks tools, and ranks candidate `.exe` files with a strict weak ordering comparator. |
| `BottleManager.swift` | Loads/saves global and per-bottle JSON configs, automatically creates isolated bottles per game, applies known DX9 defaults (e.g., *Mirror's Edge* `17410` → `dxvk`), and handles bottle deletion. |
| `GPTKImporter.swift` | Mounts a user-provided `.dmg` read-only via `hdiutil`, backs up prior payloads to `.old`, and copies both `redist/lib/external/` and `redist/lib/wine/` together using `ditto` to preserve symlinks, frameworks, and signatures. |
| `SteamBridge.swift` | Locates native macOS `steamclient.dylib`, checks if `steam_osx` is running, verifies `msteamclient` (64-bit, 32-bit, Unix) and `steam.exe`, stages DLLs into bottle `system32`/`syswow64`, and builds Steamworks environment variables. |
| `GameLauncher.swift` | Resolves `wine64`/`rosemary`/`wineserver`, composes `WINEDLLPATH` and `WINEDLLOVERRIDES`, auto-initializes prefixes via `wineboot --init`, executes games under Rosetta 2 or Rosemary, and terminates hanging prefixes via `wineserver -k`. |
| `ProcessRunner.swift` | Runs child processes with a `Sendable` lock-protected capture buffer, EOF handler cleanup, optional live terminal streaming, and guaranteed log file closure. |
| `InputPathParser.swift` | Normalizes file paths dragged and dropped into macOS Terminal/iTerm2 (backslash escapes, single/double quotes, trailing whitespace, and `~` expansion). |

### `Sources/oranges/`
| File | Responsibility |
| :--- | :--- |
| `OrangesCLI.swift` | `@main` command tree (`dashboard` default, `run`, `steam`, `gptk`, `bridge`, `config`, `kill`). |
| `DashboardCommand.swift` | POSIX `termios` raw-mode interactive dashboard with `↑`/`↓` navigation, `r`/`g` toggles, safe `Ctrl-C` terminal restoration, non-TTY fallback, and guided drag-and-drop GPTK DMG import. |

### `.github/` (CI-only; users never build the bridge)
| File | Responsibility |
| :--- | :--- |
| `.github/workflows/release.yml` | Runs tests and builds, packages, and publishes release artifacts. |
| `msteamclient/steam_helper.c` | Minimal Windows `steam.exe` launcher compiled with `mingw-w64`. Populates `HKCU\Software\Valve\Steam\ActiveProcess` for 32-bit and 64-bit `msteamclient.dll`, quotes arguments using Windows `CommandLineToArgvW` rules, spawns the target game, and forwards its exit code. |
| `msteamclient/build.py` | Python build entry point that compiles `steam.exe`, fetches Valve's Proton `msteamclient`, adapts `steamclient.so` references to `steamclient.dylib`, renames it to `msteamclient`, builds it inside a Wine source tree on the release runner, installs artifacts, and writes `bridge-meta.json`. |

### `Tests/OrangesCoreTests/`
- `OrangesCoreTests.swift` — Unit tests covering VDF parsing (including case-insensitivity), *Mirror's Edge* DXVK auto-provisioning, Rosetta 2 & Rosemary launch plans, `SteamBridge` + `D3DMetal` combined `WINEDLLPATH` / `WINEDLLOVERRIDES` composition, slugification, and drag-and-drop path unescaping.

---

## 4. CLI Command Reference

| Command | Purpose |
| :--- | :--- |
| `oranges` *(or `oranges dashboard`)* | Open the interactive arrow-key dashboard of downloaded Windows Steam games and actions. |
| `oranges run <appID \| path.exe>` | Launch a Steam game or standalone `.exe`. Supports `--runner`, `--graphics`, `--sync`, `--exe`, `--hud`, `--metal4`, `--dry-run`, and passthrough `-- <game-args>`. |
| `oranges steam list [--all]` | List downloaded Windows Steam games (or all manifests with `--all`) and bottle status (`[ready]` / `[auto]`). |
| `oranges steam reset <appID>` | Stop and delete a Steam game's automatic bottle so it recreates cleanly on next launch. |
| `oranges gptk import <path.dmg>` | Mount and extract Apple's *Evaluation environment for Windows games* `.dmg` into Oranges. |
| `oranges gptk status` | Show whether D3DMetal is imported along with source metadata. |
| `oranges bridge status` | Inspect native macOS `steamclient.dylib`, running Steam state, and built `msteamclient` / `steam.exe` artifacts. |
| `oranges config [flags]` | View or set global defaults (`--wine`, `--rosemary`, `--steam-root`, `--runner`, `--graphics`, `--sync`). |
| `oranges kill <appID \| bottleID>` | Send `wineserver -k` to a bottle using its configured host runner. |

---

## 5. Build & First-Run Checklist (macOS)

1. **Build & test Oranges:**
   ```bash
   cd Oranges
   swift build -c release
   swift test
   ```
2. **Import D3DMetal (optional, required for DX12):**
   Run `.build/release/oranges`, select **Import GPTK / D3DMetal**, download the DMG from Apple Developer, and drag-and-drop it into Terminal.
3. **Steam bridge:** `msteamclient` is compiled by CI and bundled in release archives; users never build it. Verify with `oranges bridge status`.
4. **Launch a game:**
   Ensure native macOS Steam is running and signed in, then run `.build/release/oranges` and pick the game with `↑`/`↓` + `Enter` (or run `.build/release/oranges run 17410`).

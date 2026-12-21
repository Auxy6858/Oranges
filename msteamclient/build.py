#!/usr/bin/env python3

import argparse
import datetime
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


PROTON_REPO = os.environ.get(
    "PROTON_REPO", "https://github.com/ValveSoftware/Proton.git"
)
PROTON_BRANCH = os.environ.get("PROTON_BRANCH", "proton_9.0")
WINE_REPO = os.environ.get("WINE_REPO", "https://github.com/ValveSoftware/wine.git")
WINE_BRANCH = os.environ.get("WINE_BRANCH", "proton_9.0")
MACOS_MIN = os.environ.get("MACOSX_DEPLOYMENT_TARGET", "13.0")


def run(args, *, cwd=None, env=None, capture_output=False):
    return subprocess.run(
        args,
        cwd=cwd,
        env=env,
        check=True,
        capture_output=capture_output,
        text=capture_output,
    )


def require_command(name):
    if shutil.which(name) is None:
        raise SystemExit(f"Missing required tool: {name}")


def prepend_brew_bin(formula):
    brew = shutil.which("brew")
    if brew is None:
        return
    result = run([brew, "--prefix", formula], capture_output=True)
    prefix = Path(result.stdout.strip())
    brew_bin = prefix / "bin"
    if brew_bin.is_dir():
        os.environ["PATH"] = f"{brew_bin}{os.pathsep}{os.environ['PATH']}"


def replace_once(text, old, new, description):
    if old not in text:
        raise SystemExit(description)
    return text.replace(old, new, 1)


def patch_proton_source(root):
    makefile = root / "Makefile.in"
    makefile_text = makefile.read_text(encoding="utf-8")
    if "UNIX_LIBS" not in makefile_text:
        updated = makefile_text.replace(
            "UNIXLIB   = lsteamclient.so\n",
            "UNIXLIB   = lsteamclient.so\nUNIX_LIBS = -lc++\n",
            1,
        )
        if updated == makefile_text:
            raise SystemExit(
                "Could not locate UNIXLIB line in lsteamclient/Makefile.in"
            )
        makefile.write_text(updated, encoding="utf-8")

    unixlib = root / "unixlib.cpp"
    unixlib_text = unixlib.read_text(encoding="utf-8")
    old_apple_block = """#ifdef __APPLE__
    if (getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ))
        snprintf( path, PATH_MAX, "%s/steamclient.dylib", getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ) );
    else
    {
        WARN( "Old Steam client, falling back to DYLD environment to locate native steamclient "
              "library\\n" );
        strcpy( path, "steamclient.dylib" );
    }"""
    new_apple_block = """#ifdef __APPLE__
    if (getenv( "ORANGES_STEAMCLIENT_DYLIB" ) && getenv( "ORANGES_STEAMCLIENT_DYLIB" )[0])
        snprintf( path, PATH_MAX, "%s", getenv( "ORANGES_STEAMCLIENT_DYLIB" ) );
    else if (getenv( "STEAM_CLIENT_DYLIB" ) && getenv( "STEAM_CLIENT_DYLIB" )[0])
        snprintf( path, PATH_MAX, "%s", getenv( "STEAM_CLIENT_DYLIB" ) );
    else if (getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ) && getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" )[0])
        snprintf( path, PATH_MAX, "%s/steamclient.dylib", getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ) );
    else if (getenv( "HOME" ))
        snprintf( path, PATH_MAX, "%s/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib", getenv( "HOME" ) );
    else
        strcpy( path, "/Applications/Steam.app/Contents/MacOS/steamclient.dylib" );"""
    if old_apple_block not in unixlib_text:
        raise SystemExit(
            "Could not locate __APPLE__ block in lsteamclient/unixlib.cpp"
        )
    unixlib.write_text(
        unixlib_text.replace(old_apple_block, new_apple_block, 1),
        encoding="utf-8",
    )


def rename_and_rewrite_msteamclient(root):
    paths = [
        path
        for path in root.rglob("*")
        if "lsteamclient" in path.name
    ]
    paths.sort(key=lambda path: len(path.parts), reverse=True)
    for path in paths:
        if path.exists():
            path.rename(path.with_name(path.name.replace("lsteamclient", "msteamclient")))

    for path in root.rglob("*"):
        if not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        if "lsteamclient" in text:
            path.write_text(text.replace("lsteamclient", "msteamclient"), encoding="utf-8")


def add_wine_makefile(wine_src):
    configure_ac = wine_src / "configure.ac"
    text = configure_ac.read_text(encoding="utf-8")
    entry = "WINE_CONFIG_MAKEFILE(dlls/msteamclient)\n"
    if entry not in text:
        anchor = "WINE_CONFIG_MAKEFILE(dlls/localui/tests)\n"
        if anchor not in text:
            raise SystemExit(
                "Could not locate dlls/localui/tests anchor in configure.ac"
            )
        configure_ac.write_text(
            text.replace(anchor, anchor + entry, 1),
            encoding="utf-8",
        )


def generate_wine_files(wine_src):
    make_vulkan = wine_src / "dlls" / "winevulkan" / "make_vulkan"
    vulkan_header = wine_src / "include" / "wine" / "vulkan.h"
    if make_vulkan.is_file() and os.access(make_vulkan, os.X_OK) and not vulkan_header.exists():
        run([str(make_vulkan), "-x", "vk.xml"], cwd=wine_src)
    make_specfiles = wine_src / "tools" / "make_specfiles"
    if make_specfiles.is_file() and os.access(make_specfiles, os.X_OK):
        subprocess.run([str(make_specfiles)], cwd=wine_src)
    make_requests = wine_src / "tools" / "make_requests"
    if make_requests.is_file() and os.access(make_requests, os.X_OK):
        run([str(make_requests)], cwd=wine_src)
    run(["autoheader"], cwd=wine_src)
    run(["autoconf"], cwd=wine_src)


def main():
    parser = argparse.ArgumentParser(
        description="Build Oranges' macOS msteamclient Steam bridge"
    )
    parser.add_argument(
        "--fetch-wine",
        action="store_true",
        help="Fetch Wine and build all bridge artifacts",
    )
    args = parser.parse_args()

    script_dir = Path(__file__).resolve().parent
    bridge_src = script_dir
    install_root = Path(
        os.environ.get(
            "ORANGES_BRIDGE_DIR",
            Path.home() / "Library" / "Application Support" / "Oranges" / "msteamclient",
        )
    )

    for formula in ("bison", "flex"):
        prepend_brew_bin(formula)

    for command in (
        "clang",
        "clang++",
        "git",
        "python3",
        "x86_64-w64-mingw32-gcc",
    ):
        require_command(command)

    for relative in (
        "wine/x86_64-unix",
        "wine/x86_64-windows",
        "wine/i386-windows",
    ):
        (install_root / relative).mkdir(parents=True, exist_ok=True)

    print("==> Building steam.exe helper...")
    steam_exe = install_root / "wine" / "x86_64-windows" / "steam.exe"
    run(
        [
            "x86_64-w64-mingw32-gcc",
            "-O2",
            "-municode",
            "-Wall",
            "-Wextra",
            str(bridge_src / "steam_helper.c"),
            "-o",
            str(steam_exe),
            "-ladvapi32",
        ]
    )
    artifacts = ["wine/x86_64-windows/steam.exe"]

    wine_src_value = os.environ.get("WINE_SRC")
    if not wine_src_value and not args.fetch_wine:
        print("")
        print(
            "Built steam.exe only. Pass --fetch-wine (or set "
            "WINE_SRC=/path/to/wine) to also build msteamclient."
        )
        return

    for command in (
        "autoconf",
        "bison",
        "flex",
        "i686-w64-mingw32-gcc",
    ):
        require_command(command)

    with tempfile.TemporaryDirectory(
        prefix="oranges-msteamclient.", dir=os.environ.get("TMPDIR")
    ) as work_dir_value:
        work_dir = Path(work_dir_value)

        if wine_src_value:
            wine_src = Path(wine_src_value).resolve()
        else:
            print(f"==> Fetching Wine source ({WINE_REPO} @ {WINE_BRANCH})...")
            wine_src = work_dir / "wine-src"
            run(
                [
                    "git",
                    "clone",
                    "--depth",
                    "1",
                    "--branch",
                    WINE_BRANCH,
                    WINE_REPO,
                    str(wine_src),
                ]
            )

        if not (wine_src / "dlls").is_dir():
            raise SystemExit(
                f"WINE_SRC does not look like a Wine source tree (missing dlls/): {wine_src}"
            )

        print(
            f"==> Fetching ValveSoftware/Proton ({PROTON_BRANCH}) lsteamclient..."
        )
        proton_src = work_dir / "proton"
        run(
            [
                "git",
                "clone",
                "--depth",
                "1",
                "--filter=blob:none",
                "--sparse",
                "--branch",
                PROTON_BRANCH,
                PROTON_REPO,
                str(proton_src),
            ]
        )
        run(
            ["git", "-C", str(proton_src), "sparse-checkout", "set", "lsteamclient"]
        )
        proton_commit_result = run(
            ["git", "-C", str(proton_src), "rev-parse", "HEAD"],
            capture_output=True,
        )
        proton_commit = proton_commit_result.stdout.strip()

        print("==> Patching msteamclient for macOS...")
        lsteamclient_src = proton_src / "lsteamclient"
        patch_proton_source(lsteamclient_src)

        print("==> Staging msteamclient into Wine source tree...")
        msteamclient_src = wine_src / "dlls" / "msteamclient"
        if msteamclient_src.exists():
            shutil.rmtree(msteamclient_src)
        shutil.copytree(lsteamclient_src, msteamclient_src)
        rename_and_rewrite_msteamclient(msteamclient_src)
        add_wine_makefile(wine_src)

        print("==> Generating Wine headers, syscall tables, and configure script...")
        generate_wine_files(wine_src)

        wine_build = work_dir / "wine-build"
        wine_build.mkdir()

        cpu_count = os.environ.get("JOBS")
        if cpu_count:
            jobs = cpu_count
        elif platform.system() == "Darwin":
            jobs = run(["sysctl", "-n", "hw.ncpu"], capture_output=True).stdout.strip()
        else:
            jobs = str(os.cpu_count() or 4)

        run_prefix = []
        if platform.machine() == "arm64":
            rosetta_check = subprocess.run(
                ["arch", "-x86_64", "/usr/bin/true"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if rosetta_check.returncode != 0:
                raise SystemExit(
                    "Error: Building x86-64 Wine msteamclient on Apple Silicon "
                    "requires Rosetta 2 (install via softwareupdate --install-rosetta)."
                )
            run_prefix = ["arch", "-x86_64"]

        print(
            "==> Configuring x86-64 Wine build for msteamclient "
            "(64-bit + 32-bit WoW64)..."
        )
        configure_args = [
            str(wine_src / "configure"),
            "--enable-win64",
            "--enable-archs=i386,x86_64",
            "--disable-tests",
            "--without-x",
            "--without-freetype",
            "--without-gnutls",
            "--without-vulkan",
            "--without-opengl",
            "--without-coreaudio",
            "--without-oss",
            "--without-cups",
            "--without-dbus",
            "--without-fontconfig",
            "--without-gstreamer",
            "--without-krb5",
            "--without-ldap",
            "--without-pcap",
            "--without-pcsclite",
            "--without-pulse",
            "--without-sane",
            "--without-sdl",
            "--without-udev",
            "--without-usb",
            "--without-v4l2",
            "--without-wayland",
            f'CC=clang -arch x86_64 -mmacosx-version-min={MACOS_MIN}',
            f'CXX=clang++ -arch x86_64 -mmacosx-version-min={MACOS_MIN} -std=gnu++17',
            "CROSSCC=x86_64-w64-mingw32-gcc",
            "i386_CC=i686-w64-mingw32-gcc",
            "x86_64_CC=x86_64-w64-mingw32-gcc",
        ]
        build_env = os.environ.copy()
        build_env["MACOSX_DEPLOYMENT_TARGET"] = MACOS_MIN
        run(run_prefix + configure_args, cwd=wine_build, env=build_env)

        unix_target = "dlls/msteamclient/msteamclient.so"
        makefile = wine_build / "Makefile"
        if (
            "dlls/msteamclient/x86_64-unix/msteamclient.so:"
            not in makefile.read_text(encoding="utf-8")
        ):
            unix_target = "dlls/msteamclient/msteamclient.so"
        else:
            unix_target = "dlls/msteamclient/x86_64-unix/msteamclient.so"

        print(
            f"==> Building msteamclient.dll (x86_64 & i386) and {unix_target}..."
        )
        run(
            run_prefix
            + [
                "make",
                f"-j{jobs}",
                "dlls/msteamclient/x86_64-windows/msteamclient.dll",
                "dlls/msteamclient/i386-windows/msteamclient.dll",
                unix_target,
            ],
            cwd=wine_build,
            env=build_env,
        )

        unix_output = install_root / "wine" / "x86_64-unix" / "msteamclient.so"
        win64_output = install_root / "wine" / "x86_64-windows" / "msteamclient.dll"
        win32_output = install_root / "wine" / "i386-windows" / "msteamclient.dll"
        shutil.copy2(wine_build / unix_target, unix_output)
        shutil.copy2(
            wine_build
            / "dlls"
            / "msteamclient"
            / "x86_64-windows"
            / "msteamclient.dll",
            win64_output,
        )
        shutil.copy2(
            wine_build
            / "dlls"
            / "msteamclient"
            / "i386-windows"
            / "msteamclient.dll",
            win32_output,
        )

        artifacts.extend(
            [
                "wine/x86_64-unix/msteamclient.so",
                "wine/x86_64-windows/msteamclient.dll",
                "wine/i386-windows/msteamclient.dll",
            ]
        )

        print("==> Verifying built bridge artifacts...")
        run(["lipo", "-info", str(unix_output)])
        run(
            [
                "file",
                str(unix_output),
                str(win64_output),
                str(win32_output),
                str(steam_exe),
            ]
        )

        metadata = {
            "protonCommit": proton_commit,
            "builtAt": datetime.datetime.now(datetime.timezone.utc).strftime(
                "%Y-%m-%dT%H:%M:%SZ"
            ),
            "artifacts": artifacts,
        }
        (install_root / "bridge-meta.json").write_text(
            json.dumps(metadata, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )

    print(f"==> Steam bridge installed to: {install_root}")


if __name__ == "__main__":
    main()

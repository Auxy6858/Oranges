#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

static void write_steam_registry(DWORD app_id) {
    HKEY active_key = NULL;
    if (RegCreateKeyExW(
            HKEY_CURRENT_USER,
            L"Software\\Valve\\Steam\\ActiveProcess",
            0, NULL, REG_OPTION_VOLATILE, KEY_SET_VALUE, NULL, &active_key, NULL) == ERROR_SUCCESS) {
        DWORD pid = GetCurrentProcessId();
        DWORD active_user = 1;
        const wchar_t *dll32 = L"C:\\windows\\syswow64\\msteamclient.dll";
        const wchar_t *dll64 = L"C:\\windows\\system32\\msteamclient.dll";

        RegSetValueExW(active_key, L"pid", 0, REG_DWORD, (const BYTE *)&pid, sizeof(pid));
        RegSetValueExW(active_key, L"ActiveUser", 0, REG_DWORD, (const BYTE *)&active_user, sizeof(active_user));
        RegSetValueExW(active_key, L"SteamClientDll", 0, REG_SZ,
                       (const BYTE *)dll32, (DWORD)((wcslen(dll32) + 1) * sizeof(wchar_t)));
        RegSetValueExW(active_key, L"SteamClientDll64", 0, REG_SZ,
                       (const BYTE *)dll64, (DWORD)((wcslen(dll64) + 1) * sizeof(wchar_t)));
        RegCloseKey(active_key);
    }

    HKEY steam_key = NULL;
    if (RegCreateKeyExW(
            HKEY_CURRENT_USER,
            L"Software\\Valve\\Steam",
            0, NULL, 0, KEY_SET_VALUE, NULL, &steam_key, NULL) == ERROR_SUCCESS) {
        RegSetValueExW(steam_key, L"RunningAppID", 0, REG_DWORD, (const BYTE *)&app_id, sizeof(app_id));
        RegCloseKey(steam_key);
    }
}

static BOOL ensure_capacity(wchar_t **buf, size_t *cap, size_t needed) {
    if (needed <= *cap) {
        return TRUE;
    }
    size_t next_cap = needed * 2;
    wchar_t *grown = (wchar_t *)realloc(*buf, next_cap * sizeof(wchar_t));
    if (!grown) {
        return FALSE;
    }
    *buf = grown;
    *cap = next_cap;
    return TRUE;
}

static BOOL append_quoted(wchar_t **buf, size_t *len, size_t *cap, const wchar_t *arg) {
    size_t arg_len = wcslen(arg);
    if (!ensure_capacity(buf, cap, *len + arg_len * 2 + 4)) {
        return FALSE;
    }

    if (*len > 0) {
        (*buf)[(*len)++] = L' ';
    }

    (*buf)[(*len)++] = L'"';
    size_t backslashes = 0;
    for (size_t i = 0; i < arg_len; i++) {
        if (arg[i] == L'\\') {
            backslashes++;
            continue;
        }
        if (arg[i] == L'"') {
            for (size_t b = 0; b < backslashes * 2 + 1; b++) {
                (*buf)[(*len)++] = L'\\';
            }
            backslashes = 0;
            (*buf)[(*len)++] = L'"';
            continue;
        }
        for (size_t b = 0; b < backslashes; b++) {
            (*buf)[(*len)++] = L'\\';
        }
        backslashes = 0;
        (*buf)[(*len)++] = arg[i];
    }
    for (size_t b = 0; b < backslashes * 2; b++) {
        (*buf)[(*len)++] = L'\\';
    }
    (*buf)[(*len)++] = L'"';
    (*buf)[*len] = L'\0';
    return TRUE;
}

int wmain(int argc, wchar_t **argv) {
    if (argc < 2) {
        fwprintf(stderr, L"usage: steam.exe <target.exe> [args...]\n");
        return 1;
    }

    wchar_t app_id_buf[64] = {0};
    DWORD app_id = 0;
    if (GetEnvironmentVariableW(L"SteamAppId", app_id_buf, 64) > 0) {
        app_id = (DWORD)wcstoul(app_id_buf, NULL, 10);
    }

    write_steam_registry(app_id);

    size_t cap = 512;
    size_t len = 0;
    wchar_t *cmd = (wchar_t *)calloc(cap, sizeof(wchar_t));
    if (!cmd) {
        return 1;
    }

    for (int i = 1; i < argc; i++) {
        if (!append_quoted(&cmd, &len, &cap, argv[i])) {
            free(cmd);
            return 1;
        }
    }

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    ZeroMemory(&si, sizeof(si));
    ZeroMemory(&pi, sizeof(pi));
    si.cb = sizeof(si);

    if (!CreateProcessW(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)) {
        DWORD err = GetLastError();
        fwprintf(stderr, L"steam.exe: CreateProcessW failed (%lu) for %ls\n", err, argv[1]);
        free(cmd);
        return 1;
    }

    WaitForSingleObject(pi.hProcess, INFINITE);

    DWORD exit_code = 0;
    GetExitCodeProcess(pi.hProcess, &exit_code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    free(cmd);

    return (int)exit_code;
}

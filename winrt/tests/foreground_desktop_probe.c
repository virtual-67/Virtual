/*
 * Synthetic Wine foreground/input-desktop probe.
 * It creates only its own windows and a uniquely named temporary desktop.
 * No application-specific state or focus suppression is involved.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char class_name[] = "VirtualForegroundDesktopProbe";
static HWND main_window;
static BOOL quit_requested;
static BOOL saw_activateapp_off;
static BOOL saw_activateapp_on;

static void log_foreground(const char *tag)
{
    HWND foreground = GetForegroundWindow();
    HWND desktop = GetDesktopWindow();
    char kind[16];

    if (!foreground) strcpy(kind, "zero");
    else if (foreground == desktop) strcpy(kind, "desktop");
    else if (foreground == main_window) strcpy(kind, "probe-window");
    else strcpy(kind, "other-window");

    printf("SAMPLE %s fg=%p kind=%s desktop=%p input=", tag, foreground, kind, desktop);
    {
        HDESK input = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
        char name[128] = "unavailable";
        if (input)
        {
            if (GetUserObjectInformationA(input, UOI_NAME, name, sizeof(name), NULL))
                printf("%s", name);
            else printf("unreadable");
            CloseDesktop(input);
        }
        else printf("unavailable");
    }
    printf("\n");
    fflush(stdout);
}

static LRESULT CALLBACK window_proc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
    switch (message)
    {
    case WM_ACTIVATEAPP:
        if (wparam) saw_activateapp_on = TRUE;
        else saw_activateapp_off = TRUE;
        printf("EVENT WM_ACTIVATEAPP active=%u hwnd=%p\n", (unsigned)wparam, hwnd);
        log_foreground("activateapp");
        fflush(stdout);
        return 0;
    case WM_ACTIVATE:
        printf("EVENT WM_ACTIVATE state=%u hwnd=%p\n", LOWORD(wparam), hwnd);
        log_foreground("activate");
        fflush(stdout);
        break;
    case WM_KILLFOCUS:
        printf("EVENT WM_KILLFOCUS hwnd=%p next=%p\n", hwnd, (HWND)wparam);
        log_foreground("killfocus");
        fflush(stdout);
        break;
    case WM_CLOSE:
        quit_requested = TRUE;
        DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        if (hwnd == main_window) PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcA(hwnd, message, wparam, lparam);
}

static BOOL register_window_class(void)
{
    WNDCLASSA cls;
    ZeroMemory(&cls, sizeof(cls));
    cls.lpfnWndProc = window_proc;
    cls.hInstance = GetModuleHandleA(NULL);
    cls.hCursor = LoadCursor(NULL, IDC_ARROW);
    cls.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    cls.lpszClassName = class_name;
    return RegisterClassA(&cls) != 0;
}

static BOOL input_desktop_is(const char *expected)
{
    char name[128];
    HDESK input = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
    BOOL matches = FALSE;
    if (!input) return FALSE;
    if (GetUserObjectInformationA(input, UOI_NAME, name, sizeof(name), NULL))
        matches = lstrcmpiA(name, expected) == 0;
    CloseDesktop(input);
    return matches;
}

static int run_child(const char *mode)
{
    HDESK original, temporary;
    HWND window;
    ULONGLONG deadline;
    MSG msg;

    if (strcmp(mode, "graceful") && strcmp(mode, "abrupt")) return 2;
    original = OpenInputDesktop(0, FALSE, DESKTOP_SWITCHDESKTOP | DESKTOP_READOBJECTS);
    temporary = CreateDesktopA("VirtualFocusProbe", NULL, NULL, 0, GENERIC_ALL, NULL);
    if (!original || !temporary || !SetThreadDesktop(temporary)) return 10;
    if (!register_window_class()) return 11;
    window = CreateWindowA(class_name, "Temporary desktop lifecycle probe",
                           WS_OVERLAPPEDWINDOW, 100, 100, 460, 240,
                           NULL, NULL, GetModuleHandleA(NULL), NULL);
    if (!window || !SwitchDesktop(temporary)) return 12;
    main_window = window;
    ShowWindow(window, SW_SHOW);
    SetForegroundWindow(window);
    UpdateWindow(window);
    printf("CHILD mode=%s switched=VirtualFocusProbe window=%p\n", mode, window);
    log_foreground("child-start");
    fflush(stdout);

    /* Keep a real Win32 window present while the parent observes the desktop. */
    deadline = GetTickCount64() + 2500;
    while (GetTickCount64() < deadline)
    {
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE))
        {
            TranslateMessage(&msg);
            DispatchMessageA(&msg);
        }
        Sleep(10);
    }
    if (!strcmp(mode, "abrupt")) TerminateProcess(GetCurrentProcess(), 23);
    /* Destroy the visible window, then exit without SwitchDesktop. Desktop and
     * process-handle teardown must restore Default on the server side. */
    DestroyWindow(window);
    puts("CHILD graceful-window-close; exiting without SwitchDesktop");
    fflush(stdout);
    return 0;
}

static int run_lifecycle(const char *mode)
{
    char exe[MAX_PATH], command[MAX_PATH + 64];
    STARTUPINFOA startup;
    PROCESS_INFORMATION process;
    HWND hidden;
    BOOL saw_custom = FALSE, saw_default_after = FALSE;
    DWORD child_status = STILL_ACTIVE;
    ULONGLONG deadline;

    if (strcmp(mode, "graceful") && strcmp(mode, "abrupt")) return 2;
    if (!register_window_class()) return 20;
    main_window = CreateWindowA(class_name, "Default desktop lifecycle observer",
                                WS_OVERLAPPEDWINDOW, 40, 40, 460, 240,
                                NULL, NULL, GetModuleHandleA(NULL), NULL);
    hidden = CreateWindowA(class_name, "Intentionally hidden lifecycle sentinel",
                           WS_OVERLAPPEDWINDOW, 80, 80, 300, 140,
                           NULL, NULL, GetModuleHandleA(NULL), NULL);
    if (!main_window || !hidden) return 21;
    ShowWindow(main_window, SW_SHOW);
    UpdateWindow(main_window);
    if (!input_desktop_is("Default")) return 22;
    printf("PHASE initial input=Default hidden_visible=%u\n", IsWindowVisible(hidden));
    log_foreground("initial");

    GetModuleFileNameA(NULL, exe, sizeof(exe));
    snprintf(command, sizeof(command), "\"%s\" --child %s", exe, mode);
    ZeroMemory(&startup, sizeof(startup));
    ZeroMemory(&process, sizeof(process));
    startup.cb = sizeof(startup);
    if (!CreateProcessA(exe, command, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &process))
        return 23;

    deadline = GetTickCount64() + 15000;
    while (GetTickCount64() < deadline)
    {
        MSG msg;
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE))
        {
            TranslateMessage(&msg);
            DispatchMessageA(&msg);
        }
        if (!saw_custom && input_desktop_is("VirtualFocusProbe"))
        {
            saw_custom = TRUE;
            puts("PHASE temporary input=VirtualFocusProbe");
            log_foreground("temporary");
        }
        else if (saw_custom && input_desktop_is("Default"))
        {
            saw_default_after = TRUE;
            puts("PHASE restored input=Default");
            log_foreground("restored");
            break;
        }
        Sleep(20);
    }
    WaitForSingleObject(process.hProcess, 3000);
    GetExitCodeProcess(process.hProcess, &child_status);
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);

    if (IsWindowVisible(hidden))
    {
        puts("FAIL hidden sentinel became visible");
        return 24;
    }
    printf("RESULT mode=%s custom_seen=%u default_restored=%u child_exit=%lu hidden_visible=%u\n",
           mode, saw_custom, saw_default_after, (unsigned long)child_status,
           IsWindowVisible(hidden));
    DestroyWindow(hidden);
    DestroyWindow(main_window);
    if (!saw_custom || !saw_default_after || child_status != (!strcmp(mode, "abrupt") ? 23u : 0u))
        return 25;
    puts("PASS lifecycle: input desktop returned to Default; hidden sentinel stayed hidden");
    return 0;
}

static int run_focus(BOOL custom, DWORD seconds)
{
    HDESK original = NULL, temporary = NULL;
    ULONGLONG deadline, next_sample;
    MSG msg;
    unsigned long samples = 0;

    if (custom)
    {
        original = OpenInputDesktop(0, FALSE, DESKTOP_SWITCHDESKTOP | DESKTOP_READOBJECTS);
        temporary = CreateDesktopA("VirtualFocusProbe", NULL, NULL, 0, GENERIC_ALL, NULL);
        if (!original || !temporary || !SetThreadDesktop(temporary)) return 30;
        if (!SwitchDesktop(temporary)) return 31;
    }
    if (!register_window_class()) return 32;
    main_window = CreateWindowA(class_name,
                                custom ? "Custom desktop focus probe" : "Default desktop focus probe",
                                WS_OVERLAPPEDWINDOW, 50, 50, 520, 260,
                                NULL, NULL, GetModuleHandleA(NULL), NULL);
    if (!main_window) return 33;
    ShowWindow(main_window, SW_SHOW);
    SetForegroundWindow(main_window);
    UpdateWindow(main_window);
    printf("PHASE focus-start desktop=%s hwnd=%p foreground=%p desktop-hwnd=%p\n",
           custom ? "VirtualFocusProbe" : "Default", main_window,
           GetForegroundWindow(), GetDesktopWindow());
    puts("Observe one ordinary macOS app switch away and back; no focus is forced after startup.");
    log_foreground("focus-start");
    deadline = GetTickCount64() + (ULONGLONG)seconds * 1000;
    next_sample = GetTickCount64();
    while (GetTickCount64() < deadline && !quit_requested)
    {
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE))
        {
            if (msg.message == WM_QUIT) goto done;
            TranslateMessage(&msg);
            DispatchMessageA(&msg);
        }
        if (GetTickCount64() >= next_sample)
        {
            log_foreground("periodic");
            samples++;
            next_sample = GetTickCount64() + 1000;
        }
        Sleep(20);
    }
done:
    printf("RESULT focus custom=%u samples=%lu activateapp_off=%u activateapp_on=%u\n",
           custom, samples, saw_activateapp_off, saw_activateapp_on);
    if (main_window && IsWindow(main_window)) DestroyWindow(main_window);
    if (custom && original) SwitchDesktop(original);
    if (temporary) CloseDesktop(temporary);
    if (original) CloseDesktop(original);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc >= 3 && !strcmp(argv[1], "--child")) return run_child(argv[2]);
    if (argc >= 3 && !strcmp(argv[1], "--lifecycle")) return run_lifecycle(argv[2]);
    if (argc >= 2 && !strcmp(argv[1], "--focus"))
    {
        BOOL custom = argc >= 3 && !strcmp(argv[2], "custom");
        DWORD seconds = argc >= 4 ? strtoul(argv[3], NULL, 10) : 60;
        if (!seconds || seconds > 3600) return 2;
        return run_focus(custom, seconds);
    }
    fprintf(stderr, "Usage: %s --focus [default|custom] [seconds]\n"
                    "       %s --lifecycle [graceful|abrupt]\n", argv[0], argv[0]);
    return 2;
}

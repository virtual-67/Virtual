/* Synthetic desktop lifecycle regression. No application names, kiosk settings
 * or examination software. Only windows owned by this test are created. */
#include <windows.h>
#include <stdio.h>
#include <string.h>

static LRESULT CALLBACK window_proc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
    if (message == WM_PAINT)
    {
        PAINTSTRUCT paint;
        RECT rect;
        HDC dc = BeginPaint(hwnd, &paint);
        static const char text[] = "Virtual desktop lifecycle test";
        GetClientRect(hwnd, &rect);
        FillRect(dc, &rect, GetSysColorBrush(COLOR_WINDOW));
        TextOutA(dc, 10, 10, text, sizeof(text) - 1);
        EndPaint(hwnd, &paint);
        return 0;
    }
    return DefWindowProcA(hwnd, message, wparam, lparam);
}

static void pump(DWORD milliseconds)
{
    ULONGLONG end = GetTickCount64() + milliseconds;
    MSG msg;
    do
    {
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE))
        {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        Sleep(10);
    } while (GetTickCount64() < end);
}

static BOOL input_is(const char *expected)
{
    char name[256];
    BOOL matches = FALSE;
    HDESK input = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
    if (input)
    {
        if (GetUserObjectInformationA(input, UOI_NAME, name, sizeof(name), NULL))
            matches = !strcmp(name, expected);
        CloseDesktop(input);
    }
    return matches;
}

static void phase(const char *name)
{
    printf("PHASE %s\n", name);
    fflush(stdout);
}

int main(int argc, char **argv)
{
    WNDCLASSA cls = {0};
    HWND window, hidden;
    const char *mode = argc > 1 ? argv[1] : "auto";
    cls.lpfnWndProc = window_proc;
    cls.hInstance = GetModuleHandleA(NULL);
    cls.lpszClassName = "VirtualDesktopLifecycleTest";

    if (argc > 2 && !strcmp(argv[1], "--child"))
    {
        HDESK original = OpenInputDesktop(0, FALSE, DESKTOP_SWITCHDESKTOP);
        HDESK desktop = CreateDesktopA("VirtualLifecycleTest", NULL, NULL, 0, GENERIC_ALL, NULL);
        mode = argv[2];
        if (!original || !desktop || !SetThreadDesktop(desktop)) return 10;
        if (!RegisterClassA(&cls)) return 11;
        window = CreateWindowA(cls.lpszClassName, "Virtual temporary test desktop", WS_OVERLAPPEDWINDOW,
                               120, 120, 320, 180, NULL, NULL, cls.hInstance, NULL);
        if (!window || !SwitchDesktop(desktop)) return 12;
        ShowWindow(window, SW_SHOWNOACTIVATE);
        pump(2000);
        if (!strcmp(mode, "explicit"))
        {
            if (!SwitchDesktop(original)) return 13;
            pump(500);
        }
        if (!strcmp(mode, "abrupt")) TerminateProcess(GetCurrentProcess(), 23);
        DestroyWindow(window);
        CloseDesktop(original);
        return 0;
    }

    if (strcmp(mode, "auto") && strcmp(mode, "explicit") && strcmp(mode, "abrupt")) return 2;
    if (!RegisterClassA(&cls)) return 14;
    window = CreateWindowA(cls.lpszClassName, "Virtual original test desktop", WS_OVERLAPPEDWINDOW,
                           40, 40, 360, 220, NULL, NULL, cls.hInstance, NULL);
    hidden = CreateWindowA(cls.lpszClassName, "Virtual intentionally hidden test window", WS_OVERLAPPEDWINDOW,
                           60, 60, 360, 220, NULL, NULL, cls.hInstance, NULL);
    if (!window || !hidden) return 15;
    ShowWindow(window, SW_SHOW);
    UpdateWindow(window);
    pump(1000);
    {
        ULONGLONG deadline = GetTickCount64() + 5000;
        while (!input_is("Default") && GetTickCount64() < deadline) pump(20);
        if (!input_is("Default")) return 15;
    }
    phase("initial");
    pump(1000);

    {
        char exe[MAX_PATH], cmd[MAX_PATH + 64];
        STARTUPINFOA startup = { .cb = sizeof(startup) };
        PROCESS_INFORMATION process;
        BOOL switched = FALSE, restored = FALSE;
        DWORD status;
        ULONGLONG deadline = GetTickCount64() + 15000;
        GetModuleFileNameA(NULL, exe, MAX_PATH);
        snprintf(cmd, sizeof(cmd), "\"%s\" --child %s", exe, mode);
        if (!CreateProcessA(exe, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &process)) return 16;
        while (GetTickCount64() < deadline)
        {
            pump(20);
            if (!switched && input_is("VirtualLifecycleTest"))
            {
                switched = TRUE;
                phase("temporary");
            }
            else if (switched && input_is("Default"))
            {
                restored = TRUE;
                phase("restored");
                pump(1500);
                break;
            }
        }
        if (WaitForSingleObject(process.hProcess, 2000) != WAIT_OBJECT_0
                || !GetExitCodeProcess(process.hProcess, &status)) return 17;
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        if (!switched || !restored || status != (!strcmp(mode, "abrupt") ? 23u : 0u)) return 18;
    }
    if (IsWindowVisible(hidden)) return 19;
    DestroyWindow(hidden);
    DestroyWindow(window);
    puts("DESKTOP_LIFECYCLE: server returned to Default; hidden Win32 window stayed hidden");
    return 0;
}

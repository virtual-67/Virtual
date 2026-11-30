/* Destroying a window with a D3DMetal client surface while another thread presents.
 *
 * Reproduces a CEF <select> popup deadlock (20.11.2026): CEF closed a <select> popup
 * (DestroyWindow on its UI thread) while the WPF thread handled a "surface presented"
 * event. macdrv_DestroyWindow held win_data_mutex and then released the window's client
 * surfaces (win32u surfaces_lock); client_surface_present holds surfaces_lock and then
 * takes win_data_mutex. Both threads waited forever.
 *
 * Thread "present": one window with a D3D11 swap chain, presents and pumps messages.
 * Thread "popups":  creates a popup with its own swap chain, presents, destroys it; repeat.
 * A watchdog fails the test if either thread stops making progress.
 *
 *   x86_64-w64-mingw32-gcc -O1 -o surface_destroy_race.exe surface_destroy_race.c \
 *       -ld3d11 -ldxgi -luser32
 *   WINEPREFIX=<room> runtime/bin/virtual surface_destroy_race.exe [seconds]
 * Exit 0 = no hang, 1 = hang (deadlock), 2 = setup failed. Needs a D3DMetal room.
 */
#define COBJMACROS
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <stdio.h>

static volatile LONG present_count, popup_count, stop, setup_failed;

static LRESULT CALLBACK wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static void pump(void)
{
    MSG msg;
    while (PeekMessageW(&msg, 0, 0, 0, PM_REMOVE))
    {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

static BOOL create_swapchain(HWND hwnd, ID3D11Device **device, ID3D11DeviceContext **context,
                             IDXGISwapChain **swapchain, ID3D11RenderTargetView **rtv)
{
    DXGI_SWAP_CHAIN_DESC desc = {0};
    ID3D11Texture2D *backbuffer;
    HRESULT hr;

    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.OutputWindow = hwnd;
    desc.Windowed = TRUE;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                                       D3D11_SDK_VERSION, &desc, swapchain, device, NULL, context);
    if (FAILED(hr))
    {
        printf("D3D11CreateDeviceAndSwapChain failed: %#lx\n", hr);
        return FALSE;
    }
    IDXGISwapChain_GetBuffer(*swapchain, 0, &IID_ID3D11Texture2D, (void **)&backbuffer);
    ID3D11Device_CreateRenderTargetView(*device, (ID3D11Resource *)backbuffer, NULL, rtv);
    ID3D11Texture2D_Release(backbuffer);
    return TRUE;
}

static void draw(ID3D11DeviceContext *context, IDXGISwapChain *swapchain, ID3D11RenderTargetView *rtv, float shade)
{
    float color[4] = {shade, 0.3f, 0.6f, 1.0f};
    ID3D11DeviceContext_ClearRenderTargetView(context, rtv, color);
    IDXGISwapChain_Present(swapchain, 0, 0);
}

static void release_all(ID3D11Device *device, ID3D11DeviceContext *context,
                        IDXGISwapChain *swapchain, ID3D11RenderTargetView *rtv)
{
    ID3D11RenderTargetView_Release(rtv);
    IDXGISwapChain_Release(swapchain);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
}

static DWORD WINAPI present_thread(void *arg)
{
    ID3D11Device *device; ID3D11DeviceContext *context;
    IDXGISwapChain *swapchain; ID3D11RenderTargetView *rtv;
    HWND hwnd = CreateWindowW(L"race", L"present", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                              100, 100, 400, 300, 0, 0, 0, 0);

    if (!create_swapchain(hwnd, &device, &context, &swapchain, &rtv))
    {
        InterlockedExchange(&setup_failed, 1);
        return 0;
    }
    while (!stop)
    {
        draw(context, swapchain, rtv, (present_count % 60) / 60.0f);
        pump();
        InterlockedIncrement(&present_count);
    }
    release_all(device, context, swapchain, rtv);
    DestroyWindow(hwnd);
    return 0;
}

static DWORD WINAPI popup_thread(void *arg)
{
    while (!stop)
    {
        ID3D11Device *device; ID3D11DeviceContext *context;
        IDXGISwapChain *swapchain; ID3D11RenderTargetView *rtv;
        HWND hwnd = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE, L"race", L"",
                                    WS_POPUP | WS_VISIBLE, 200 + popup_count % 50, 200, 160, 120, 0, 0, 0, 0);
        int i;

        if (!create_swapchain(hwnd, &device, &context, &swapchain, &rtv))
        {
            InterlockedExchange(&setup_failed, 1);
            return 0;
        }
        for (i = 0; i < 3; i++)
        {
            draw(context, swapchain, rtv, i / 3.0f);
            pump();
        }
        /* Like Chromium: the window goes first, the swap chain is released later. */
        DestroyWindow(hwnd);
        pump();
        release_all(device, context, swapchain, rtv);
        InterlockedIncrement(&popup_count);
    }
    return 0;
}

int main(int argc, char **argv)
{
    WNDCLASSW cls = {0};
    int seconds = argc > 1 ? atoi(argv[1]) : 60, elapsed;
    LONG last_present = -1, last_popup = -1, idle = 0;
    HANDLE threads[2];

    setvbuf(stdout, NULL, _IONBF, 0);
    cls.lpfnWndProc = wndproc;
    cls.hInstance = GetModuleHandleW(NULL);
    cls.lpszClassName = L"race";
    cls.hbrBackground = GetStockObject(BLACK_BRUSH);
    RegisterClassW(&cls);

    threads[0] = CreateThread(NULL, 0, present_thread, NULL, 0, NULL);
    threads[1] = CreateThread(NULL, 0, popup_thread, NULL, 0, NULL);

    for (elapsed = 0; elapsed < seconds; elapsed++)
    {
        Sleep(1000);
        if (setup_failed)
        {
            printf("FAIL setup (no D3D11 swap chain)\n");
            TerminateProcess(GetCurrentProcess(), 2);
        }
        if (present_count == last_present || popup_count == last_popup) idle++;
        else idle = 0;
        last_present = present_count; last_popup = popup_count;
        if (idle >= 8)
        {
            printf("HANG after %d s: presents=%ld popups=%ld (no progress for %ld s)\n",
                   elapsed + 1, present_count, popup_count, idle);
            if (GetEnvironmentVariableA("RACE_HOLD", NULL, 0)) Sleep(60000);
            TerminateProcess(GetCurrentProcess(), 1);
        }
    }
    stop = 1;
    if (WaitForMultipleObjects(2, threads, TRUE, 10000) != WAIT_OBJECT_0)
    {
        printf("HANG at shutdown: presents=%ld popups=%ld\n", present_count, popup_count);
        TerminateProcess(GetCurrentProcess(), 1);
    }
    printf("OK %d s: presents=%ld popups=%ld\n", seconds, present_count, popup_count);
    return 0;
}

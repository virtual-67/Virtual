/* DirectX 12 wirklich benutzen: Gerät, Befehlsliste, Render-Target blau löschen, in einen
 * Readback-Puffer kopieren und das Pixel prüfen. Prüft die ganze Kette (D3DMetal bzw.
 * vkd3d → Metal) statt nur D3D12CreateDevice. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <stdio.h>

#define SIZE 64
static int checks, failures;
static void check(int ok, const char *what)
{
    checks++;
    if (!ok) { failures++; printf("FEHLER: %s\n", what); }
}

int main(void)
{
    ID3D12Device *device = NULL;
    HRESULT hr = D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device);
    check(SUCCEEDED(hr), "D3D12CreateDevice");
    if (FAILED(hr)) { printf("D3D12: 0/1 (hr=%08lx)\n", hr); return 1; }

    IDXGIFactory4 *factory = NULL;
    if (SUCCEEDED(CreateDXGIFactory2(0, &IID_IDXGIFactory4, (void **)&factory))) {
        IDXGIAdapter1 *adapter = NULL;
        if (SUCCEEDED(IDXGIFactory4_EnumAdapters1(factory, 0, &adapter))) {
            DXGI_ADAPTER_DESC1 desc;
            IDXGIAdapter1_GetDesc1(adapter, &desc);
            printf("Adapter: %ls\n", desc.Description);
            IDXGIAdapter1_Release(adapter);
        }
        IDXGIFactory4_Release(factory);
    }

    D3D12_COMMAND_QUEUE_DESC qd = { D3D12_COMMAND_LIST_TYPE_DIRECT };
    ID3D12CommandQueue *queue = NULL;
    check(SUCCEEDED(ID3D12Device_CreateCommandQueue(device, &qd, &IID_ID3D12CommandQueue, (void **)&queue)), "CreateCommandQueue");
    ID3D12CommandAllocator *alloc = NULL;
    check(SUCCEEDED(ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT, &IID_ID3D12CommandAllocator, (void **)&alloc)), "CreateCommandAllocator");
    ID3D12GraphicsCommandList *list = NULL;
    check(SUCCEEDED(ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, NULL, &IID_ID3D12GraphicsCommandList, (void **)&list)), "CreateCommandList");

    D3D12_HEAP_PROPERTIES def = { D3D12_HEAP_TYPE_DEFAULT }, rb = { D3D12_HEAP_TYPE_READBACK };
    D3D12_RESOURCE_DESC tex = { D3D12_RESOURCE_DIMENSION_TEXTURE2D, 0, SIZE, SIZE, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, { 1, 0 },
                                D3D12_TEXTURE_LAYOUT_UNKNOWN, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET };
    D3D12_CLEAR_VALUE clear = { DXGI_FORMAT_R8G8B8A8_UNORM, { { 0.0f, 0.0f, 1.0f, 1.0f } } };
    ID3D12Resource *target = NULL, *readback = NULL;
    check(SUCCEEDED(ID3D12Device_CreateCommittedResource(device, &def, D3D12_HEAP_FLAG_NONE, &tex, D3D12_RESOURCE_STATE_RENDER_TARGET,
                                                         &clear, &IID_ID3D12Resource, (void **)&target)), "Render-Target anlegen");
    UINT64 pitch = 256, total = pitch * SIZE;
    D3D12_RESOURCE_DESC buf = { D3D12_RESOURCE_DIMENSION_BUFFER, 0, total, 1, 1, 1, DXGI_FORMAT_UNKNOWN, { 1, 0 },
                                D3D12_TEXTURE_LAYOUT_ROW_MAJOR, D3D12_RESOURCE_FLAG_NONE };
    check(SUCCEEDED(ID3D12Device_CreateCommittedResource(device, &rb, D3D12_HEAP_FLAG_NONE, &buf, D3D12_RESOURCE_STATE_COPY_DEST,
                                                         NULL, &IID_ID3D12Resource, (void **)&readback)), "Readback-Puffer anlegen");

    D3D12_DESCRIPTOR_HEAP_DESC hd = { D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 1 };
    ID3D12DescriptorHeap *heap = NULL;
    check(SUCCEEDED(ID3D12Device_CreateDescriptorHeap(device, &hd, &IID_ID3D12DescriptorHeap, (void **)&heap)), "RTV-Heap anlegen");
    if (failures) { printf("D3D12: %d/%d\n", checks - failures, checks); return 1; }
    D3D12_CPU_DESCRIPTOR_HANDLE rtv;
    heap->lpVtbl->GetCPUDescriptorHandleForHeapStart(heap, &rtv);   /* C-ABI: Rückgabe über Zeiger */
    ID3D12Device_CreateRenderTargetView(device, target, NULL, rtv);

    const float blue[4] = { 0.0f, 0.0f, 1.0f, 1.0f };
    ID3D12GraphicsCommandList_ClearRenderTargetView(list, rtv, blue, 0, NULL);
    D3D12_RESOURCE_BARRIER barrier = { D3D12_RESOURCE_BARRIER_TYPE_TRANSITION };
    barrier.Transition.pResource = target;
    barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
    D3D12_TEXTURE_COPY_LOCATION dst = { readback, D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT };
    dst.PlacedFootprint.Footprint.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    dst.PlacedFootprint.Footprint.Width = SIZE;
    dst.PlacedFootprint.Footprint.Height = SIZE;
    dst.PlacedFootprint.Footprint.Depth = 1;
    dst.PlacedFootprint.Footprint.RowPitch = (UINT)pitch;
    D3D12_TEXTURE_COPY_LOCATION src = { target, D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX };
    ID3D12GraphicsCommandList_CopyTextureRegion(list, &dst, 0, 0, 0, &src, NULL);
    check(SUCCEEDED(ID3D12GraphicsCommandList_Close(list)), "Befehlsliste schließen");
    ID3D12CommandQueue_ExecuteCommandLists(queue, 1, (ID3D12CommandList **)&list);

    ID3D12Fence *fence = NULL;
    check(SUCCEEDED(ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence)), "Fence anlegen");
    HANDLE done = CreateEventW(NULL, FALSE, FALSE, NULL);
    ID3D12CommandQueue_Signal(queue, fence, 1);
    ID3D12Fence_SetEventOnCompletion(fence, 1, done);
    check(WaitForSingleObject(done, 10000) == WAIT_OBJECT_0, "GPU fertig (Fence)");

    unsigned char *pixels = NULL;
    D3D12_RANGE range = { 0, (SIZE_T)total };
    check(SUCCEEDED(ID3D12Resource_Map(readback, 0, &range, (void **)&pixels)) && pixels, "Readback lesen");
    if (pixels) {
        unsigned char *p = pixels + pitch * (SIZE / 2) + 4 * (SIZE / 2);
        printf("Pixel: %u %u %u %u\n", p[0], p[1], p[2], p[3]);
        check(p[0] < 8 && p[1] < 8 && p[2] > 247, "Bild ist blau");
    }
    printf("D3D12: %d/%d\n", checks - failures, checks);
    return failures ? 1 : 0;
}

#include "Hooks.h"
#include "Interfaces.h"
#include "Features.h"
#include "Config.h"
#include "MinHook.h"
#include "PatternScan.h"
#include "imgui.h"
#include "imgui_impl_win32.h"
#include "imgui_impl_dx9.h"
#include <atomic>
#include <cstring>

extern IMGUI_IMPL_API LRESULT ImGui_ImplWin32_WndProcHandler(HWND, UINT, WPARAM, LPARAM);

namespace trainer {

// ---------------------------------------------------------------------------
// Thunk decoder
// ---------------------------------------------------------------------------
namespace {
std::optional<int> DecodeBody(const uint8_t* c, size_t n) {
    size_t i = 0;
#ifdef _WIN64
    if (n < 3 || c[0] != 0x48 || c[1] != 0x8B || c[2] != 0x01) return std::nullopt; // mov rax,[rcx]
    i = 3;
    constexpr int kPtr = 8;
#else
    if (n < 2 || c[0] != 0x8B || c[1] != 0x01) return std::nullopt;                 // mov eax,[ecx]
    i = 2;
    constexpr int kPtr = 4;
#endif
    if (n < i + 2 || c[i] != 0xFF) return std::nullopt;                              // jmp [eax+disp]
    int32_t disp = 0;
    if (c[i + 1] == 0x20) {
        disp = 0;
    } else if (c[i + 1] == 0x60 && n >= i + 3) {
        disp = static_cast<int8_t>(c[i + 2]);
    } else if (c[i + 1] == 0xA0 && n >= i + 6) {
        std::memcpy(&disp, c + i + 2, 4);
    } else {
        return std::nullopt;
    }
    if (disp < 0 || disp % kPtr != 0) return std::nullopt;
    int idx = disp / kPtr;
    if (idx > 1024) return std::nullopt; // implausible vtable
    return idx;
}
} // namespace

std::optional<int> DecodeVirtualThunk(const uint8_t* code, size_t available) {
    if (!code || available == 0) return std::nullopt;
    if (code[0] == 0xE9 && available >= 5) { // incremental-link jump stub
        int32_t rel = 0;
        std::memcpy(&rel, code + 1, 4);
        uint8_t buf[16] = {};
        if (!SafeReadRaw(reinterpret_cast<uintptr_t>(code) + 5 + rel, buf, sizeof(buf)))
            return std::nullopt;
        return DecodeBody(buf, sizeof(buf));
    }
    return DecodeBody(code, available);
}

bool SelfTestDecoder() {
#ifdef _WIN64
    const uint8_t a[] = {0x48,0x8B,0x01,0xFF,0x60,0x28};              // slot 5
    const uint8_t b[] = {0x48,0x8B,0x01,0xFF,0xA0,0x00,0x01,0,0};     // disp 0x100 -> slot 32
    const uint8_t c[] = {0x48,0x8B,0x01,0xFF,0x20};                   // slot 0
#else
    const uint8_t a[] = {0x8B,0x01,0xFF,0x60,0x14};                   // slot 5
    const uint8_t b[] = {0x8B,0x01,0xFF,0xA0,0x80,0x00,0,0};          // disp 0x80 -> slot 32
    const uint8_t c[] = {0x8B,0x01,0xFF,0x20};                        // slot 0
#endif
    const uint8_t bad[] = {0x90,0x90,0x90,0x90,0x90,0x90};
    return DecodeVirtualThunk(a, sizeof(a)) == 5 &&
           DecodeVirtualThunk(b, sizeof(b)) == 32 &&
           DecodeVirtualThunk(c, sizeof(c)) == 0 &&
           !DecodeVirtualThunk(bad, sizeof(bad));
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------
namespace {
std::atomic<bool> g_installed{false};
std::atomic<bool> g_unhooked{false};
std::atomic<bool> g_tickActive{false};

// D3D9
using EndSceneFn = HRESULT(WINAPI*)(IDirect3DDevice9*);
using ResetFn    = HRESULT(WINAPI*)(IDirect3DDevice9*, D3DPRESENT_PARAMETERS*);
EndSceneFn g_origEndScene = nullptr;
ResetFn    g_origReset = nullptr;
void* g_endSceneTarget = nullptr;
void* g_resetTarget = nullptr;
bool g_minhookInit = false;

bool g_imguiReady = false;
HWND g_hwnd = nullptr;
WNDPROC g_origWndProc = nullptr;

// CreateMove VMT swap
#ifdef _WIN64
#define TR_TC
#else
#define TR_TC __thiscall
#endif
using CreateMoveFn = void (TR_TC*)(IBaseClientDLL*, int, float, bool);
// Compile-time guard: if the l4d2 header's CreateMove has a different
// signature than the hook below, the build fails here instead of the game
// crashing at runtime.
static_assert(std::is_same_v<decltype(&IBaseClientDLL::CreateMove),
                             void (IBaseClientDLL::*)(int, float, bool)>,
              "IBaseClientDLL::CreateMove signature differs from the hook; fix hkCreateMove");

CreateMoveFn g_origCreateMove = nullptr;
void** g_clientVtable = nullptr;
int g_createMoveIndex = -1;
FrameSnapshot g_tickSnap;

// ---- CInput / CUserCmd (silent aim, auto-strafe) ----
IInput* g_input = nullptr;
bool g_inputResolveAttempted = false;
bool g_inputSigWarned = false;

IInput* ResolveCInput() {
    if (g_input) return g_input;
    if (g_inputResolveAttempted) return nullptr; // don't rescan every tick on failure
    g_inputResolveAttempted = true;

    if (g_CInputSig.pattern.empty()) {
        if (!g_inputSigWarned) {
            TR_LOG("CInput: g_CInputSig.pattern is unset -- silent aim / auto-strafe stay gated "
                   "(recipe: bottom of features/Gameplay.cpp)");
            g_inputSigWarned = true;
        }
        return nullptr;
    }
    uintptr_t match = ScanModule("client.dll", g_CInputSig.pattern);
    if (!match) { TR_LOG("CInput: pattern not found in client.dll"); return nullptr; }

    int32_t operand = 0;
    if (!SafeReadRaw(match + g_CInputSig.operandOffset, &operand, 4)) {
        TR_LOG("CInput: could not read operand at match+%d", g_CInputSig.operandOffset);
        return nullptr;
    }
#ifdef _WIN64
    uintptr_t varAddr = match + g_CInputSig.instrLen + static_cast<int64_t>(operand);
#else
    uintptr_t varAddr = static_cast<uintptr_t>(static_cast<uint32_t>(operand));
#endif
    void* instance = nullptr;
    ModuleRange mr = GetModuleRange("client.dll");
    if (!mr.Contains(varAddr, sizeof(void*)) || !SafeReadRaw(varAddr, &instance, sizeof(instance)) || !instance ||
        !mr.Contains(reinterpret_cast<uintptr_t>(instance))) {
        TR_LOG("CInput: resolved address 0x%p / instance %p is outside client.dll -- pattern or offsets are wrong",
               (void*)varAddr, instance);
        return nullptr;
    }
    g_input = static_cast<IInput*>(instance);
    TR_LOG("CInput resolved: %p", (void*)g_input);
    return g_input;
}

// ---- tick ----
void RunTick(int seq) {
    BuildSnapshot(g_tickSnap);
    PublishSnapshot(g_tickSnap);
    if (g_tickSnap.valid) OnTick(g_tickSnap, seq);
}

#ifdef _WIN64
void hkCreateMove(IBaseClientDLL* self, int seq, float ft, bool active) {
#else
void __fastcall hkCreateMove(IBaseClientDLL* self, void* /*edx*/, int seq, float ft, bool active) {
#endif
    g_origCreateMove(self, seq, ft, active);
    if (g_unhooked) return;
    // Modifying the CUserCmd (silent aim / auto-strafe) must happen AFTER the
    // original CreateMove has filled it in and BEFORE the engine sends it,
    // which is exactly this point.
    try { RunTick(seq); } catch (const std::exception& e) { TR_LOG("tick exception: %s", e.what()); }
}

// ---- window proc ----
LRESULT CALLBACK hkWndProc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (!g_unhooked) {
        if (m == WM_KEYDOWN && w == (WPARAM)g_Cfg.menuKey && !(l & (1 << 30)))
            g_MenuOpen = !g_MenuOpen;
        if (m == WM_KILLFOCUS) ReleaseAllInput();
        if (g_MenuOpen) {
            if (ImGui_ImplWin32_WndProcHandler(h, m, w, l)) return TRUE;
            if (m >= WM_MOUSEFIRST && m <= WM_MOUSELAST) return TRUE; // keep clicks out of the game
        }
    }
    return CallWindowProcW(g_origWndProc, h, m, w, l);
}

// ---- D3D9 ----
HRESULT WINAPI hkEndScene(IDirect3DDevice9* dev) {
    if (g_unhooked) return g_origEndScene(dev);

    if (!g_imguiReady) {
        D3DDEVICE_CREATION_PARAMETERS cp{};
        if (SUCCEEDED(dev->GetCreationParameters(&cp)) && cp.hFocusWindow) {
            g_hwnd = cp.hFocusWindow;
            ImGui::CreateContext();
            ImGui_ImplWin32_Init(g_hwnd);
            ImGui_ImplDX9_Init(dev);
            g_origWndProc = reinterpret_cast<WNDPROC>(
                SetWindowLongPtrW(g_hwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(hkWndProc)));
            g_imguiReady = (g_origWndProc != nullptr);
            TR_LOG("ImGui init %s (hwnd=%p)", g_imguiReady ? "OK" : "FAILED", (void*)g_hwnd);
        }
        if (!g_imguiReady) return g_origEndScene(dev);
    }

    // Fallback when the tick hook is not active: keep the world snapshot and
    // gameplay logic alive from the render thread instead.
    if (!g_tickActive) { try { RunTick(-1); } catch (...) {} } // -1: no sequence_number, CUserCmd edits unavailable here

    ImGui_ImplDX9_NewFrame();
    ImGui_ImplWin32_NewFrame();
    ImGui::NewFrame();
    if (g_MenuOpen) DrawMenu();
    DrawOverlay(ImGui::GetBackgroundDrawList(), ImGui::GetIO().DisplaySize);
    ImGui::EndFrame();
    ImGui::Render();
    ImGui_ImplDX9_RenderDrawData(ImGui::GetDrawData());
    return g_origEndScene(dev);
}

HRESULT WINAPI hkReset(IDirect3DDevice9* dev, D3DPRESENT_PARAMETERS* pp) {
    if (g_unhooked || !g_imguiReady) return g_origReset(dev, pp);
    ImGui_ImplDX9_InvalidateDeviceObjects();
    HRESULT hr = g_origReset(dev, pp);
    if (SUCCEEDED(hr)) ImGui_ImplDX9_CreateDeviceObjects();
    return hr;
}

LRESULT CALLBACK DummyProc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcW(h, m, w, l); }

// Finds the shared d3d9.dll code addresses through a throwaway device.
bool GetD3D9Targets(void*& endScene, void*& reset) {
    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = DummyProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"trainer_dummy";
    RegisterClassExW(&wc);
    HWND w = CreateWindowW(wc.lpszClassName, L"", WS_OVERLAPPED, 0, 0, 16, 16, nullptr, nullptr, wc.hInstance, nullptr);
    bool ok = false;
    if (w) {
        IDirect3D9* d3d = Direct3DCreate9(D3D_SDK_VERSION);
        if (d3d) {
            D3DPRESENT_PARAMETERS pp{};
            pp.Windowed = TRUE;
            pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
            pp.hDeviceWindow = w;
            pp.BackBufferFormat = D3DFMT_UNKNOWN;
            IDirect3DDevice9* dev = nullptr;
            if (SUCCEEDED(d3d->CreateDevice(D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, w,
                          D3DCREATE_SOFTWARE_VERTEXPROCESSING | D3DCREATE_DISABLE_DRIVER_MANAGEMENT, &pp, &dev)) && dev) {
                void** vt = *reinterpret_cast<void***>(dev);
                // IDirect3DDevice9 slots from d3d9.h declaration order: Reset=16, EndScene=42.
                reset = vt[16];
                endScene = vt[42];
                ok = reset && endScene;
                dev->Release();
            }
            d3d->Release();
        }
        DestroyWindow(w);
    }
    UnregisterClassW(wc.lpszClassName, wc.hInstance);
    return ok;
}

bool WriteVtableSlot(void** slot, void* value) {
    DWORD old = 0;
    if (!VirtualProtect(slot, sizeof(void*), PAGE_READWRITE, &old)) return false;
    *slot = value;
    DWORD tmp = 0;
    VirtualProtect(slot, sizeof(void*), old, &tmp);
    return true;
}

bool InstallCreateMove() {
    if (!g_Interfaces.client) return false;
    auto pmf = &IBaseClientDLL::CreateMove;
    const void* thunk = nullptr;
    std::memcpy(&thunk, &pmf, sizeof(thunk));
    auto idx = DecodeVirtualThunk(static_cast<const uint8_t*>(thunk), 16);
    if (!idx) {
        TR_LOG("CreateMove: thunk shape not recognised, tick hook NOT installed "
               "(inspect the bytes at %p in x64dbg and extend DecodeBody)", thunk);
        return false;
    }
    void** vt = *reinterpret_cast<void***>(g_Interfaces.client);
    {   // the slot must be committed memory before we read or write it
        MEMORY_BASIC_INFORMATION mbi{};
        if (!VirtualQuery(vt + *idx, &mbi, sizeof(mbi)) || mbi.State != MEM_COMMIT) return false;
    }
    g_clientVtable = vt;
    g_createMoveIndex = *idx;
    g_origCreateMove = reinterpret_cast<CreateMoveFn>(vt[*idx]);
    if (!g_origCreateMove || !WriteVtableSlot(&vt[*idx], reinterpret_cast<void*>(&hkCreateMove))) {
        g_origCreateMove = nullptr;
        return false;
    }
    TR_LOG("CreateMove hooked: vtable slot %d (decoded from compiler thunk), original=%p",
           *idx, (void*)g_origCreateMove);
    return true;
}

// Single cleanup path shared by failed init and normal shutdown.
void Teardown() {
    g_unhooked = true;
    ReleaseAllInput();
    if (g_clientVtable && g_origCreateMove && g_createMoveIndex >= 0) {
        WriteVtableSlot(&g_clientVtable[g_createMoveIndex], reinterpret_cast<void*>(g_origCreateMove));
    }
    g_tickActive = false;
    if (g_minhookInit) {
        if (g_endSceneTarget) MH_DisableHook(g_endSceneTarget);
        if (g_resetTarget) MH_DisableHook(g_resetTarget);
        MH_RemoveHook(MH_ALL_HOOKS);
        MH_Uninitialize();
        g_minhookInit = false;
    }
    if (g_hwnd && g_origWndProc && GetWindowLongPtrW(g_hwnd, GWLP_WNDPROC) == (LONG_PTR)hkWndProc)
        SetWindowLongPtrW(g_hwnd, GWLP_WNDPROC, (LONG_PTR)g_origWndProc);
    // ImGui context and this module deliberately stay alive: a game thread may
    // still be inside a trampoline or hkEndScene, and we cannot prove otherwise.
    g_installed = false;
}
} // namespace

bool InstallHooks() {
    if (g_installed) return true;
    g_unhooked = false;

    if (MH_Initialize() != MH_OK) { TR_LOG("MH_Initialize failed"); return false; }
    g_minhookInit = true;

    if (!GetD3D9Targets(g_endSceneTarget, g_resetTarget)) {
        TR_LOG("could not obtain d3d9 EndScene/Reset (is the game using D3D9?)");
        Teardown();
        return false;
    }
    if (MH_CreateHook(g_endSceneTarget, reinterpret_cast<void*>(&hkEndScene),
                      reinterpret_cast<void**>(&g_origEndScene)) != MH_OK ||
        MH_CreateHook(g_resetTarget, reinterpret_cast<void*>(&hkReset),
                      reinterpret_cast<void**>(&g_origReset)) != MH_OK) {
        TR_LOG("MH_CreateHook failed");
        Teardown();
        return false;
    }
    if (MH_EnableHook(g_endSceneTarget) != MH_OK || MH_EnableHook(g_resetTarget) != MH_OK) {
        TR_LOG("MH_EnableHook failed");
        Teardown(); // rolls back whichever one did enable
        return false;
    }

    // CreateMove is independent: failure leaves no partial patch of its own
    // and the overlay + fallback tick keep working.
    if (SelfTestDecoder()) g_tickActive = InstallCreateMove();
    else TR_LOG("thunk decoder self-test FAILED, tick hook skipped");

    g_installed = true;
    TR_LOG("hooks installed (tick hook %s)", g_tickActive ? "active" : "inactive, using EndScene fallback");
    return true;
}

CUserCmd* GetUserCmdForEditing(int seq) {
    IInput* in = ResolveCInput();
    if (!in) return nullptr;
    CUserCmd* cmd = in->GetUserCmd(seq); // UNVERIFIED method name/signature, see Common.h note
    if (!cmd) return nullptr;
    ModuleRange mr = GetModuleRange("client.dll");
    if (!mr.Contains(reinterpret_cast<uintptr_t>(cmd), sizeof(CUserCmd))) {
        TR_LOG("GetUserCmdForEditing: returned pointer outside client.dll, refusing to touch it");
        return nullptr;
    }
    return cmd;
}

void RemoveHooks() { Teardown(); }
bool HooksInstalled() { return g_installed; }
bool TickHookActive() { return g_tickActive; }

} // namespace trainer

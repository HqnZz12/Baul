// Hooks.h
//
// Two hooks, both published only after every step succeeded and rolled back
// together if a later step fails:
//   1. IDirect3DDevice9::EndScene and ::Reset (MinHook inline hooks on the
//      d3d9.dll code, found via a throwaway device). Drives the ImGui menu
//      and the ESP/radar overlay.
//   2. IBaseClientDLL::CreateMove (VMT swap). Used as the per-tick callback
//      for aim, trigger, movement, recoil, weapon and anti-effect logic.
//
// The CreateMove vtable index is NOT hardcoded. MSVC compiles
// &IBaseClientDLL::CreateMove (a pointer to a virtual member) into a tiny
// thunk "load vtable; jump through slot N". DecodeVirtualThunk reads N out
// of that thunk, so the index always matches the hl2sdk-l4d2 header you
// compiled against. If the thunk has a shape we don't recognise the hook is
// not installed and tick features stay off (logged), instead of guessing.
//
// What this hook does NOT give us: the CUserCmd. Getting it needs CInput
// (a pointer and the commands-array offset), neither of which was provided
// or verified for this build, so silent aim, auto-strafe and cmd-based
// movement are gated. Everything else works through public interfaces.
#pragma once
#include "Common.h"

namespace trainer {

// Pure: decodes "mov eax,[ecx]; jmp [eax+disp]" (x86) or
// "mov rax,[rcx]; jmp [rax+disp]" (x64) and returns disp / pointer size.
// Follows one leading E9 jump (incremental-linking thunk). nullopt if the
// bytes are not one of the recognised shapes.
std::optional<int> DecodeVirtualThunk(const uint8_t* code, size_t available);

// Pure: same decoding over a byte buffer, used by the self-test below.
bool SelfTestDecoder();

// CUserCmd access for silent aim / auto-strafe. Resolves g_CInputSig (see
// Config.h) once, the first time any feature that needs it is enabled;
// nullptr while the signature is unset or does not match. `seq` is the
// sequence_number CreateMove was called with.
CUserCmd* GetUserCmdForEditing(int seq);

bool InstallHooks();
void RemoveHooks();   // disables hooks and restores originals; the DLL stays mapped
bool HooksInstalled();

// True once CreateMove is hooked and delivering ticks.
bool TickHookActive();

} // namespace trainer

// Features.h
#pragma once
#include "Common.h"
#include "EntityCache.h"
#include "imgui.h"

namespace trainer {

// ---- Menu.cpp ----
extern bool g_MenuOpen;
void DrawMenu();

// ---- features/Render.cpp : ESP + radar, drawn from EndScene ----
// Reads only the published snapshot; never calls into game code except
// bone transforms for skeleton/aim-point drawing.
void DrawOverlay(ImDrawList* dl, const ImVec2& displaySize);

// ---- features/Gameplay.cpp : everything that runs once per tick ----
// Called from the CreateMove hook (or EndScene if that hook is inactive).
// seq is the sequence_number CreateMove was called with, needed to fetch the
// CUserCmd for silent aim / auto-strafe; pass -1 when calling from a context
// that doesn't have one (those two features then simply stay gated for that
// tick instead of touching the wrong command).
void OnTick(const FrameSnapshot& snap, int seq);
// Releases any key/mouse state we hold (+attack, +jump...). Called on
// disable, focus loss and shutdown so nothing stays stuck down.
void ReleaseAllInput();
// Short human-readable list of which features are gated and why. Shown in
// the menu so "enabled but silently doing nothing" never happens.
std::vector<std::string> GetFeatureStatus();

} // namespace trainer

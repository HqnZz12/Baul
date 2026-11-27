#include "Features.h"
#include "Config.h"
#include "Hooks.h"
#include "NetvarManager.h"

namespace trainer {

bool g_MenuOpen = false;

static const char* kBones[] = {"Head", "Neck", "Chest"};

void DrawMenu() {
    ImGui::SetNextWindowSize(ImVec2(460, 520), ImGuiCond_FirstUseEver);
    if (!ImGui::Begin("L4D2 trainer", &g_MenuOpen)) { ImGui::End(); return; }

    if (ImGui::BeginTabBar("tabs")) {
        if (ImGui::BeginTabItem("Aim")) {
            ImGui::Checkbox("Aimbot (hold key)", &g_Cfg.aimbot);
            ImGui::SliderFloat("FOV (deg)", &g_Cfg.aimFovDeg, 0.5f, 30.0f);
            ImGui::SliderFloat("Smoothing (1 = snap, uncalibrated)", &g_Cfg.aimSmooth, 1.0f, 30.0f);
            int b = static_cast<int>(g_Cfg.aimBone);
            if (ImGui::Combo("Bone", &b, kBones, 3)) g_Cfg.aimBone = static_cast<AimBone>(b);
            ImGui::Checkbox("Visible only (trace)", &g_Cfg.aimVisibleOnly);
            ImGui::Checkbox("Silent aim (needs CInput sig, see Status)", &g_Cfg.silentAim);
            ImGui::Checkbox("Ignore downed / incapacitated", &g_Cfg.ignoreIncap);
            ImGui::Checkbox("Target witch", &g_Cfg.targetWitch);
            ImGui::Separator();
            ImGui::Checkbox("Triggerbot (hold X1 mouse button)", &g_Cfg.trigger);
            ImGui::SliderInt("Delay (ms)", &g_Cfg.triggerDelayMs, 0, 300);
            ImGui::SliderFloat("Hit chance", &g_Cfg.triggerHitChance, 0.1f, 1.0f);
            ImGui::Separator();
            ImGui::Checkbox("No recoil", &g_Cfg.noRecoil);
            ImGui::Checkbox("No spread (needs netvar, see Status)", &g_Cfg.noSpread);
            ImGui::EndTabItem();
        }
        if (ImGui::BeginTabItem("Visuals")) {
            ImGui::Checkbox("ESP", &g_Cfg.esp);
            ImGui::Checkbox("Box", &g_Cfg.espBox);
            ImGui::Checkbox("Skeleton", &g_Cfg.espSkeleton);
            ImGui::Checkbox("Name", &g_Cfg.espName);
            ImGui::Checkbox("Health", &g_Cfg.espHealth);
            ImGui::Checkbox("Distance", &g_Cfg.espDistance);
            ImGui::Checkbox("Weapon", &g_Cfg.espWeapon);
            ImGui::ColorEdit4("Team", g_Cfg.colTeam);
            ImGui::ColorEdit4("Enemy visible", g_Cfg.colEnemyVis);
            ImGui::ColorEdit4("Enemy hidden", g_Cfg.colEnemyHid);
            ImGui::Separator();
            ImGui::Checkbox("Radar", &g_Cfg.radar);
            ImGui::SliderFloat("Radar range (units)", &g_Cfg.radarRange, 300.0f, 6000.0f);
            ImGui::SliderFloat("Radar size (px)", &g_Cfg.radarSize, 100.0f, 400.0f);
            ImGui::Separator();
            ImGui::Checkbox("FOV changer", &g_Cfg.fovChanger);
            ImGui::SliderFloat("FOV", &g_Cfg.fovValue, 60.0f, 140.0f);
            ImGui::Checkbox("Thirdperson toggle (F6)", &g_Cfg.thirdperson);
            ImGui::Checkbox("Anti-flash", &g_Cfg.antiFlash);
            ImGui::Checkbox("No sleep", &g_Cfg.noSleep);
            ImGui::Checkbox("No smoke", &g_Cfg.noSmoke);
            ImGui::EndTabItem();
        }
        if (ImGui::BeginTabItem("Misc")) {
            ImGui::Checkbox("Bunnyhop (hold space)", &g_Cfg.bhop);
            ImGui::Checkbox("Auto-strafe (needs CInput sig, see Status)", &g_Cfg.autoStrafe);
            ImGui::Checkbox("Fast reload (experimental)", &g_Cfg.fastReload);
            ImGui::Checkbox("No deploy (needs netvar, see Status)", &g_Cfg.noDeploy);
            ImGui::EndTabItem();
        }
        if (ImGui::BeginTabItem("Status")) {
            ImGui::TextWrapped("Netvar tree built: %s", g_Netvars.IsBuilt() ? "yes" : "NO");
            ImGui::TextWrapped("Tick hook: %s", TickHookActive() ? "active" : "inactive");
            if (ImGui::Button("Dump netvars to netvars.txt")) g_Netvars.DumpToFile("netvars.txt");
            ImGui::Separator();
            auto status = GetFeatureStatus();
            if (status.empty()) ImGui::TextUnformatted("No gated features among the enabled ones.");
            for (const auto& line : status) ImGui::TextWrapped("- %s", line.c_str());
            ImGui::Separator();
            if (ImGui::Button("Unhook (module stays mapped)")) RemoveHooks();
            ImGui::EndTabItem();
        }
        ImGui::EndTabBar();
    }
    ImGui::End();
}

} // namespace trainer

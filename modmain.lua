-- ============================================================================
-- 死亡回档与停尸间恢复 (Death Checkpoint & Morgue Recovery)
-- 适用于《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特，API Version 6）
-- ============================================================================

local CheckpointManager = GLOBAL.require("checkpoint_manager")
local DeathInterceptor = GLOBAL.require("death_interceptor")
local MorgueIntegration = GLOBAL.require("morgue_integration")

-- 读取配置项与安全兜底默认值
local ROLLING_PREV_SAVE = GetModConfigData("rolling_prev_save")
if ROLLING_PREV_SAVE == nil then
    ROLLING_PREV_SAVE = true
end

local POPUP_DELAY = GetModConfigData("popup_delay")
if type(POPUP_DELAY) ~= "number" then
    POPUP_DELAY = 0.8
end

local INACTIVE_ALTAR_BTN = GetModConfigData("inactive_altar_btn") or "disabled"

local MORGUE_ARCHIVE_ENABLED = GetModConfigData("morgue_archive_enabled")
if MORGUE_ARCHIVE_ENABLED == nil then
    MORGUE_ARCHIVE_ENABLED = true
end

local MAX_MORGUE_ARCHIVES = GetModConfigData("max_morgue_archives")
if type(MAX_MORGUE_ARCHIVES) ~= "number" then
    MAX_MORGUE_ARCHIVES = 10
end

-- 1. 安装底层 SaveIndex（轮转备份上一份存档）与 PlayerDeaths（停尸间备份 ID 绑定）原型 Hook
CheckpointManager.InstallHooks({
    rolling_prev_save = ROLLING_PREV_SAVE,
    morgue_archive_enabled = MORGUE_ARCHIVE_ENABLED,
    max_morgue_archives = MAX_MORGUE_ARCHIVES,
})

-- 二次兜底：gamelogic.lua 加载 PlayerDeaths 后确保 OnDeath 钩子已挂载
AddGamePostInit(function()
    CheckpointManager._hooks_installed = false
    CheckpointManager.InstallHooks()
end)

-- 2. 在进入世界后：触发跨世界落地结算 + 拦截角色死亡回调弹出抉择窗口
AddSimPostInit(function(wilson)
    CheckpointManager._hooks_installed = false
    CheckpointManager.InstallHooks()

    CheckpointManager.ScheduleTransitionSettlement(wilson)

    DeathInterceptor.AttachToPlayer(wilson, {
        popup_delay = POPUP_DELAY,
        inactive_altar_btn = INACTIVE_ALTAR_BTN,
        rolling_prev_save = ROLLING_PREV_SAVE,
        morgue_archive_enabled = MORGUE_ARCHIVE_ENABLED,
    })
end)

-- 3. 增强主菜单/读档菜单下的停尸间界面 (MorgueScreen)，支持查看与一键恢复死亡存档
AddClassPostConstruct("screens/morguescreen", function(screen)
    MorgueIntegration.EnhanceMorgueScreen(screen)
end)

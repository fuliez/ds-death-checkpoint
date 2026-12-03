-- ============================================================================
-- DeathInterceptor: 拦截玩家死亡流程并桥接抉择弹窗与原版死亡/复活/删档逻辑
-- 兼容本体 / 巨人国 / 海难 / 哈姆雷特（含跨世界复活 file_load 安全直通）
-- ============================================================================

local CheckpointManager = require "checkpoint_manager"
local DeathChoiceScreen = require "screens/death_choice_screen"

local DeathInterceptor = {}

DeathInterceptor.config = {
    popup_delay = 0.8,
    inactive_altar_btn = "disabled",
    rolling_prev_save = true,
    morgue_archive_enabled = true,
}

local MODE_CN_NAMES = {
    survival = "地表世界",
    cave = "洞穴/远古",
    shipwrecked = "海难世界",
    volcano = "火山内部",
    porkland = "哈姆雷特",
    adventure = "冒险模式",
}

local function GetCauseDisplayName(wilson, cause)
    local c = type(cause) == "string" and string.lower(cause) or "unknown"
    if c == "nil" then
        if wilson and wilson.prefab == "waxwell" then
            c = "charlie"
        else
            c = "darkness"
        end
    elseif c == "unknown" then
        c = "shenanigans"
    elseif c == "moose" then
        c = "moose1"
    end
    local names = rawget(_G, "STRINGS") and STRINGS.NAMES
    if type(names) == "table" then
        local found = names[string.upper(c)]
        if type(found) == "string" and found ~= "" then
            return found
        end
        if type(names.SHENANIGANS) == "string" then
            return names.SHENANIGANS
        end
    end
    return tostring(cause or "未知原因")
end

-- 检测当前是否有可用复活手段，并返回原版判定结果 + 单个复活按钮的友好说明文案
local function EvaluateResurrectionState(wilson, cause)
    local res_comp = wilson and wilson.components and wilson.components.resurrectable
    if res_comp == nil then
        return {
            can_resurrect = false,
            cached_method = nil,
            label = "使用祭坛复活",
            detail = "当前无已激活的祭坛或复活物",
        }
    end

    local ok, can_res = pcall(function()
        return res_comp:CanResurrect(cause)
    end)
    if not ok or not can_res then
        return {
            can_resurrect = false,
            cached_method = nil,
            label = "使用祭坛复活",
            detail = "当前无已激活的祭坛或复活物",
        }
    end

    local cached_method = res_comp.resurrectionmethod
    local source_name = "复活祭坛"

    -- 按原版 FindClosestResurrector 完全一致的优先级识别即将触发的复活源名称
    if cause == "drowning" then
        if cached_method == "amphibious" then
            source_name = "两栖自救"
        elseif cached_method == "ballphins" then
            source_name = "海豚救援"
        elseif wilson.components.inventory ~= nil then
            local body_item = wilson.components.inventory:GetEquippedItem(EQUIPSLOTS.BODY)
            local neck_item = EQUIPSLOTS.NECK ~= nil and wilson.components.inventory:GetEquippedItem(EQUIPSLOTS.NECK) or nil
            if body_item ~= nil and body_item.prefab == "armor_lifejacket" then
                source_name = "救生衣冲滩"
            elseif (body_item ~= nil and body_item.prefab == "amulet")
                or (neck_item ~= nil and neck_item.prefab == "amulet")
            then
                source_name = "生命护符"
            end
        end
    else
        local identified = false
        if wilson.components.inventory ~= nil then
            local body_item = wilson.components.inventory:GetEquippedItem(EQUIPSLOTS.BODY)
            local neck_item = EQUIPSLOTS.NECK ~= nil and wilson.components.inventory:GetEquippedItem(EQUIPSLOTS.NECK) or nil
            if (body_item ~= nil and body_item.prefab == "amulet")
                or (neck_item ~= nil and neck_item.prefab == "amulet")
            then
                source_name = "生命护符"
                identified = true
            end
        end

        if not identified then
            local closest_res = nil
            local closest_dist = 0
            for _, ent in pairs(Ents) do
                if ent.components and ent.components.resurrector and ent.components.resurrector:CanBeUsed() then
                    local d = ent:GetDistanceSqToInst(wilson)
                    if closest_res == nil or d < closest_dist then
                        closest_res = ent
                        closest_dist = d
                    end
                end
            end

            if closest_res ~= nil then
                if closest_res.prefab == "resurrectionstone" then
                    source_name = "复活祭坛"
                elseif closest_res.prefab == "resurrectionstatue" then
                    source_name = "肉块雕像"
                elseif closest_res.prefab == "lifeplant" then
                    source_name = "魔力花"
                else
                    local disp = closest_res.GetBasicDisplayName and closest_res:GetBasicDisplayName() or nil
                    if type(disp) == "string" and disp ~= "" and disp ~= "MISSING NAME" then
                        source_name = disp
                    else
                        source_name = "复活点"
                    end
                end
                identified = true
            end
        end

        if not identified and SaveGameIndex and SaveGameIndex.CanUseExternalResurector and SaveGameIndex:CanUseExternalResurector() then
            local ext_res = SaveGameIndex:GetResurrector()
            if type(ext_res) == "string" and ext_res ~= "" then
                local file_part = string.match(ext_res, "^([^:]+):") or ext_res
                local mode_part = string.match(file_part, "^([^_]+)_") or file_part
                local world_cn = MODE_CN_NAMES[mode_part] or mode_part
                source_name = world_cn .. "复活点"
            end
        end
    end

    return {
        can_resurrect = true,
        cached_method = cached_method,
        source_name = source_name,
        label = "使用复活 (" .. source_name .. ")",
        detail = "按原版优先级触发：" .. source_name,
    }
end

-- 在调用原版 OnPlayerDeath 期间临时锁定 CanResurrect 返回值，确保与弹窗选择严格一致
local function InvokeOriginalDeathWithOverride(orig_fn, wilson, data, force_resurrect, cached_method)
    local res_comp = wilson and wilson.components and wilson.components.resurrectable
    local orig_can_res = res_comp and rawget(res_comp, "CanResurrect") or nil
    local proto = res_comp and getmetatable(res_comp) and getmetatable(res_comp).__index or nil

    if res_comp ~= nil then
        res_comp.CanResurrect = function(self)
            if force_resurrect then
                self.resurrectionmethod = cached_method
                return true
            else
                self.resurrectionmethod = nil
                return false
            end
        end
    end

    local ok, err = pcall(orig_fn, wilson, data)

    if res_comp ~= nil then
        if orig_can_res ~= nil then
            res_comp.CanResurrect = orig_can_res
        elseif proto ~= nil then
            res_comp.CanResurrect = nil
        end
    end

    if not ok then
        error(err)
    end
end

local function ReloadCurrentSaveSlot()
    local slot = (SaveGameIndex and SaveGameIndex:GetCurrentSaveSlot()) or 1
    if global_loading_widget then
        global_loading_widget:SetEnabled(true)
    end
    TheFrontEnd:Fade(false, 0.6, function()
        StartNextInstance({
            reset_action = RESET_ACTION.LOAD_SLOT,
            save_slot = slot,
        })
    end)
end

local function HandleInterceptedDeath(wilson, data, orig_ondeath_fn)
    local event_data = type(data) == "table" and data or { cause = "unknown" }
    local cause = event_data.cause or "unknown"

    -- 跨世界复活落地触发的 file_load 必须无条件直通原版逻辑
    if cause == "file_load" then
        return orig_ondeath_fn(wilson, event_data)
    end

    if wilson._dc_death_handling then
        return
    end
    wilson._dc_death_handling = true

    if wilson.HUD then
        wilson.HUD:Hide()
    end
    if wilson.components and wilson.components.health then
        wilson.components.health.invincible = true
    end

    TheMixer:PushMix("death")

    -- 在死亡瞬间立即评估复活状态与死因信息
    local res_state = EvaluateResurrectionState(wilson, cause)
    local slot = (SaveGameIndex and SaveGameIndex:GetCurrentSaveSlot()) or 1
    local cur_mode = (SaveGameIndex and SaveGameIndex:GetCurrentMode(slot)) or "survival"
    local cur_cave_level = nil
    if cur_mode == "cave" then
        local w = GetWorld()
        cur_cave_level = (w and w.topology and w.topology.level_number)
            or (SaveGameIndex and SaveGameIndex.GetCurrentCaveLevel and SaveGameIndex:GetCurrentCaveLevel(slot))
            or 1
    end
    local cur_mode_cn = CheckpointManager.FormatModeLabel(cur_mode, cur_cave_level)
    local cur_day = (GetClock() and (GetClock().numcycles or 0) + 1) or 1
    local days_survived = (GetClock() and GetClock().numcycles) or 0
    local cause_cn = GetCauseDisplayName(wilson, cause)

    local death_meta = {
        killed_by = cause,
        days_survived = days_survived,
        character = wilson.prefab or "wilson",
        location = (wilson.components.area_aware and wilson.components.area_aware.current_area and wilson.components.area_aware.current_area.story) or "unknown",
        world = (GetWorld() and GetWorld().meta and GetWorld().meta.level_id) or cur_mode,
    }

    local function openChoiceDialog()
        CheckpointManager.QuerySlotCheckpoints(slot, function(cp_info)
            -- 若死亡瞬间恰好处于大地图等覆盖层，先安全退回主视野再弹出死亡抉择窗
            local top_screen = TheFrontEnd and TheFrontEnd:GetActiveScreen() or nil
            if top_screen ~= nil and top_screen.name == "MapScreen" then
                TheFrontEnd:PopScreen(top_screen)
            end

            local was_already_paused = IsPaused()
            if not was_already_paused then
                SetPause(true, "death_checkpoint")
            end

            local function leaveDialogState()
                if not was_already_paused and IsPaused() then
                    SetPause(false, "death_checkpoint")
                end
                TheMixer:PopMix("death")
            end

            local screen = DeathChoiceScreen({
                character = wilson.prefab or "wilson",
                cur_day = cur_day,
                days_survived = days_survived,
                cause_cn = cause_cn,
                cur_mode = cur_mode,
                mode_cn = cur_mode_cn,
                is_adventure = (cur_mode == "adventure"),
                checkpoint_info = cp_info,
                res_state = res_state,
                inactive_altar_btn = DeathInterceptor.config.inactive_altar_btn,
                morgue_archive_enabled = DeathInterceptor.config.morgue_archive_enabled and (cur_mode ~= "adventure"),

                on_reload_latest = function()
                    leaveDialogState()
                    ReloadCurrentSaveSlot()
                end,

                on_reload_prev = function()
                    CheckpointManager.RestoreRollingPrevToSlot(slot, function(ok)
                        leaveDialogState()
                        ReloadCurrentSaveSlot()
                    end)
                end,

                on_resurrect = function()
                    leaveDialogState()
                    InvokeOriginalDeathWithOverride(
                        orig_ondeath_fn,
                        wilson,
                        event_data,
                        true,
                        res_state.cached_method
                    )
                end,

                on_accept_death = function()
                    if DeathInterceptor.config.morgue_archive_enabled and cur_mode ~= "adventure" then
                        CheckpointManager.ArchiveSlotForMorgue(slot, death_meta, function(archive_id)
                            CheckpointManager._pending_morgue_archive_id = archive_id
                            leaveDialogState()
                            InvokeOriginalDeathWithOverride(orig_ondeath_fn, wilson, event_data, false, nil)
                        end)
                    else
                        leaveDialogState()
                        InvokeOriginalDeathWithOverride(orig_ondeath_fn, wilson, event_data, false, nil)
                    end
                end,
            })

            TheFrontEnd:PushScreen(screen)
        end)
    end

    local delay = tonumber(DeathInterceptor.config.popup_delay) or 0
    if delay > 0 then
        scheduler:ExecuteInTime(delay, openChoiceDialog)
    else
        openChoiceDialog()
    end
end

-- 在 SimPostInit 阶段精准替换 gamelogic.lua 注册在玩家身上的 death 回调闭包
function DeathInterceptor.AttachToPlayer(wilson, cfg)
    if type(cfg) == "table" then
        for k, v in pairs(cfg) do
            DeathInterceptor.config[k] = v
        end
    end

    if wilson == nil or wilson._dc_interceptor_attached then
        return
    end
    wilson._dc_interceptor_attached = true

    -- 若玩家本局使用祭坛/护符复活，重置标记以确保后续再次死亡仍能正常弹窗
    wilson:ListenForEvent("resurrect", function(inst)
        inst._dc_death_handling = false
    end)

    local listeners = wilson.event_listeners and wilson.event_listeners["death"] and wilson.event_listeners["death"][wilson]
    if type(listeners) ~= "table" then
        return
    end

    local target_idx = nil
    local orig_fn = nil
    for i, fn in ipairs(listeners) do
        local info = debug and debug.getinfo and debug.getinfo(fn, "S") or nil
        local src = info and info.source and string.lower(info.source) or ""
        if string.find(src, "gamelogic.lua", 1, true) ~= nil then
            target_idx = i
            orig_fn = fn
            break
        end
    end

    -- 兜底：若未开启 debug.getinfo 或路径被包装，取最后一个非本文件监听器（StartGame 在角色构造末尾注册）
    if orig_fn == nil and #listeners > 0 then
        target_idx = #listeners
        orig_fn = listeners[target_idx]
    end

    if orig_fn ~= nil and target_idx ~= nil then
        local wrapped_fn = function(inst, data)
            return HandleInterceptedDeath(wilson, data, orig_fn)
        end
        listeners[target_idx] = wrapped_fn

        local listening = wilson.event_listening and wilson.event_listening["death"] and wilson.event_listening["death"][wilson]
        if type(listening) == "table" then
            for j, lfn in ipairs(listening) do
                if lfn == orig_fn then
                    listening[j] = wrapped_fn
                    break
                end
            end
        end
    end
end

return DeathInterceptor

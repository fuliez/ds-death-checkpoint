-- ============================================================================
-- CheckpointManager: 多世界存档轮转备份与停尸间归档恢复核心管理器
-- 兼容《饥荒：单机版》本体 / 巨人国 (RoG) / 海难 (SW) / 哈姆雷特 (Hamlet)
-- ============================================================================

local CheckpointManager = {}

local MORGUE_INDEX_FILE = "dc_morgue_index"
local PREV_META_PREFIX = "dc_prev_meta_"
local PREV_FILE_PREFIX = "dc_prev_f_"
local MORGUE_FILE_PREFIX = "dc_morgue_"

local STANDARD_MODES = { "survival", "shipwrecked", "volcano", "porkland", "adventure" }

CheckpointManager.config = {
    rolling_prev_save = true,
    morgue_archive_enabled = true,
    max_morgue_archives = 10,
}

CheckpointManager._hooks_installed = false
CheckpointManager._morgue_index_cache = nil
CheckpointManager._pending_morgue_archive_id = nil
CheckpointManager._suppress_save_hook = false
CheckpointManager._save_in_progress = false

local MODE_CN_LABELS = {
    survival = "地表世界",
    cave = "洞穴/远古",
    shipwrecked = "海难世界",
    volcano = "火山内部",
    porkland = "哈姆雷特",
    adventure = "冒险模式",
}

local function FormatModeLabel(mode, cave_level)
    if mode == "cave" then
        local lvl = tonumber(cave_level) or 1
        if lvl == 1 then
            return "洞穴一层"
        elseif lvl == 2 then
            return "洞穴二层"
        else
            return "洞穴第 " .. tostring(lvl) .. " 层"
        end
    end
    return MODE_CN_LABELS[mode] or tostring(mode or "未知世界")
end

-- 判断槽位是否处于「尚未完成落盘结算的跨世界中转态」
-- 正常 SaveCurrent() 落盘后会清空 direction、followers 与 modes[mode].playerdata；
-- 若任一跨世界中转字段仍存在，说明目标世界文件尚未与 saveindex 同步落盘。
local function IsUnsettledTransitionSlot(slot_data)
    if type(slot_data) ~= "table" then
        return false
    end
    local mode = slot_data.current_mode
    if type(mode) ~= "string" or mode == "" or mode == "empty" then
        return false
    end
    if slot_data.direction ~= nil then
        return true
    end
    if type(slot_data.modes) == "table" and type(slot_data.modes[mode]) == "table" then
        if slot_data.modes[mode].playerdata ~= nil then
            return true
        end
    end
    if slot_data.followers ~= nil
        or slot_data.clock_data ~= nil
        or slot_data.seasondata ~= nil
        or slot_data.volcanodata ~= nil
        or slot_data.hounded_data ~= nil
    then
        return true
    end
    return false
end

local function IsValidSlotFilename(name)
    return type(name) == "string" and name ~= "" and string.sub(name, 1, 7) ~= "latest_"
end

-- 将文件名末尾的槽位号重映射到目标槽位（支持多位数槽位，如 survival_1 -> survival_3，cave_1_2_1 -> cave_1_2_3）
local function RemapSlotFilename(filename, target_slot)
    if type(filename) ~= "string" then
        return filename
    end
    local prefix = string.match(filename, "^(.+)_%d+$")
    if prefix ~= nil then
        return prefix .. "_" .. tostring(target_slot)
    end
    return filename
end

-- 重映射 resurrectors / worldentrances 的 "<filename>:<GUID>" 键名
local function RemapGuidMapKeys(tbl, target_slot)
    if type(tbl) ~= "table" then
        return tbl
    end
    local out = {}
    for k, v in pairs(tbl) do
        if type(k) == "string" then
            local file_part, guid_part = string.match(k, "^([^:]+):(.+)$")
            if file_part ~= nil and guid_part ~= nil then
                out[RemapSlotFilename(file_part, target_slot) .. ":" .. guid_part] = v
            else
                out[k] = v
            end
        else
            out[k] = v
        end
    end
    return out
end

-- 从槽位表提取展示用的当前模式、洞穴层级与存活天数
local function ExtractSlotSummary(slot_data)
    if type(slot_data) ~= "table" then
        return nil
    end
    local mode = slot_data.current_mode
    if type(mode) ~= "string" or mode == "" or mode == "empty" then
        return nil
    end
    local day = 1
    local world = 1
    local cave_level = nil
    local mdata = type(slot_data.modes) == "table" and slot_data.modes[mode] or nil
    if type(mdata) == "table" then
        day = mdata.day or 1
        world = mdata.world or 1
        if mode == "cave" then
            local cur_cave = mdata.current_cave or 1
            if type(mdata.current_level) == "table" and tonumber(mdata.current_level[cur_cave]) ~= nil then
                cave_level = tonumber(mdata.current_level[cur_cave])
            elseif type(mdata.file) == "string" then
                local _, parsed_lvl = string.match(mdata.file, "^cave_(%d+)_(%d+)_")
                cave_level = tonumber(parsed_lvl) or tonumber(world) or 1
            else
                cave_level = tonumber(world) or 1
            end
        end
        -- 若处于未结算的跨世界 playerdata 态（例如旧档尚未追赶 mdata.day），优先按 playerdata.age 校正天数显示
        if type(mdata.playerdata) == "table"
            and type(mdata.playerdata.age) == "table"
            and type(mdata.playerdata.age.age) == "number"
        then
            local day_len = (rawget(_G, "TUNING") and TUNING.TOTAL_DAY_TIME) or 480
            local age_day = math.floor(mdata.playerdata.age.age / day_len) + 1
            if age_day > day then
                day = age_day
            end
        end
    end
    -- 若当前处于洞穴或火山且天数尚未写入，尝试参考主世界天数以便展示更直观
    if day <= 1 and type(slot_data.modes) == "table" then
        if mode == "cave" and type(slot_data.modes.survival) == "table" and (slot_data.modes.survival.day or 0) > day then
            day = slot_data.modes.survival.day
        elseif mode == "volcano" and type(slot_data.modes.shipwrecked) == "table" and (slot_data.modes.shipwrecked.day or 0) > day then
            day = slot_data.modes.shipwrecked.day
        end
    end
    return {
        mode = mode,
        cave_level = cave_level,
        mode_label = FormatModeLabel(mode, cave_level),
        day = day,
        world = world,
        character = slot_data.character or "wilson",
        save_id = slot_data.save_id,
        dlc = deepcopy(slot_data.dlc or {}),
    }
end

-- 收集某个槽位可能拥有的全部持久化存档文件名（去重）
local function CollectCandidateSlotFiles(slot_data, slot_num)
    local seen = {}
    local list = {}
    local function add(fname)
        if IsValidSlotFilename(fname) and not seen[fname] then
            seen[fname] = true
            table.insert(list, fname)
        end
    end

    if type(slot_data) == "table" and type(slot_data.modes) == "table" then
        for mode, mdata in pairs(slot_data.modes) do
            if type(mdata) == "table" then
                add(mdata.file)
                if type(mdata.files) == "table" then
                    for _, f in pairs(mdata.files) do
                        add(f)
                    end
                end
            end
        end
        if slot_num ~= nil then
            for _, smode in ipairs(STANDARD_MODES) do
                if slot_data.modes[smode] ~= nil then
                    add(smode .. "_" .. tostring(slot_num))
                end
            end
            local cave_data = slot_data.modes.cave
            if type(cave_data) == "table" then
                local max_caves = tonumber(cave_data.num_caves) or 0
                for cnum = 1, max_caves do
                    for lnum = 1, 2 do
                        add("cave_" .. tostring(cnum) .. "_" .. tostring(lnum) .. "_" .. tostring(slot_num))
                    end
                end
            end
        end
    end

    return list
end

-- 顺序校验哪些候选持久化文件实际存在
local function FilterExistingFiles(candidates, cb)
    local existing = {}
    local total = #candidates
    if total == 0 then
        if cb then cb(existing) end
        return
    end
    local idx = 1
    local function step()
        if idx > total then
            if cb then cb(existing) end
            return
        end
        local fname = candidates[idx]
        idx = idx + 1
        TheSim:CheckPersistentStringExists(fname, function(exists)
            if exists then
                table.insert(existing, fname)
            end
            step()
        end)
    end
    step()
end

-- 顺序复制一组持久化文件：{ { src = "...", dst = "..." }, ... }
local function CopyPersistentFileList(copy_pairs, cb)
    local total = #copy_pairs
    local copied = {}
    if total == 0 then
        if cb then cb(true, copied) end
        return
    end
    local idx = 1
    local all_ok = true
    local function step()
        if idx > total then
            if cb then cb(all_ok, copied) end
            return
        end
        local pair = copy_pairs[idx]
        idx = idx + 1
        TheSim:GetPersistentString(pair.src, function(load_success, str)
            if load_success and type(str) == "string" and #str > 0 then
                TheSim:SetPersistentString(pair.dst, str, ENCODE_SAVES, function()
                    copied[pair.src] = pair.dst
                    step()
                end)
            else
                all_ok = false
                step()
            end
        end)
    end
    step()
end

-- 顺序擦除一组持久化文件（静默，不闪烁前台保存图标以免干扰）
local function SilentErasePersistentFiles(filenames, cb)
    local list = {}
    if type(filenames) == "table" then
        for _, f in pairs(filenames) do
            if type(f) == "string" and f ~= "" then
                table.insert(list, f)
            end
        end
    end
    local total = #list
    if total == 0 then
        if cb then cb() end
        return
    end
    local idx = 1
    local function step()
        if idx > total then
            if cb then cb() end
            return
        end
        local fname = list[idx]
        idx = idx + 1
        TheSim:CheckPersistentStringExists(fname, function(exists)
            if exists then
                TheSim:ErasePersistentString(fname, function()
                    step()
                end)
            else
                step()
            end
        end)
    end
    step()
end

-- 读取磁盘上的 Lua 表持久化文件
local function LoadPersistentTable(filename, cb)
    TheSim:CheckPersistentStringExists(filename, function(exists)
        if not exists then
            if cb then cb(nil) end
            return
        end
        TheSim:GetPersistentString(filename, function(load_success, str)
            if load_success and type(str) == "string" and #str > 0 then
                local ok, tbl = RunInSandbox(str)
                if ok and type(tbl) == "table" then
                    if cb then cb(tbl) end
                    return
                end
            end
            if cb then cb(nil) end
        end)
    end)
end

-- 写入 Lua 表持久化文件
local function SavePersistentTable(filename, tbl, cb)
    local data = DataDumper(tbl, nil, false)
    TheSim:SetPersistentString(filename, data, ENCODE_SAVES, function()
        if cb then cb(true) end
    end)
end

-- 读取磁盘上最近一次已落盘的 saveindex 中指定槽位的数据（防止内存态临时改动如 followers 污染快照）
local function ReadOnDiskSlotData(slot_num, cb)
    local index_name = (SaveGameIndex and SaveGameIndex.GetSaveIndexName and SaveGameIndex:GetSaveIndexName()) or "saveindex"
    LoadPersistentTable(index_name, function(disk_data)
        if type(disk_data) == "table" and type(disk_data.slots) == "table" and type(disk_data.slots[slot_num]) == "table" then
            if cb then cb(disk_data.slots[slot_num]) end
        elseif SaveGameIndex and SaveGameIndex.data and SaveGameIndex.data.slots and SaveGameIndex.data.slots[slot_num] then
            if cb then cb(deepcopy(SaveGameIndex.data.slots[slot_num])) end
        else
            if cb then cb(nil) end
        end
    end)
end

-- 将归档的 slot_data 重映射到 target_slot
local function BuildRemappedSlotData(src_slot_data, target_slot, existing_orig_files)
    local slot_copy = deepcopy(src_slot_data)
    local valid_orig_set = {}
    for _, f in ipairs(existing_orig_files or {}) do
        valid_orig_set[f] = true
    end

    if type(slot_copy.modes) == "table" then
        for mode, mdata in pairs(slot_copy.modes) do
            if type(mdata) == "table" then
                if IsValidSlotFilename(mdata.file) then
                    mdata.file = RemapSlotFilename(mdata.file, target_slot)
                else
                    mdata.file = nil
                end
                if type(mdata.files) == "table" then
                    local new_files = {}
                    local seen = {}
                    for _, f in pairs(mdata.files) do
                        if IsValidSlotFilename(f) and (next(valid_orig_set) == nil or valid_orig_set[f]) then
                            local rf = RemapSlotFilename(f, target_slot)
                            if not seen[rf] then
                                seen[rf] = true
                                table.insert(new_files, rf)
                            end
                        end
                    end
                    mdata.files = new_files
                end
                -- 若该模式在候选文件中存在主存档但 mdata.file 为空（如曾跨世界离开），补齐其文件名以通过 VerifyFiles
                if mdata.file == nil and mode ~= "cave" then
                    for orig_f, _ in pairs(valid_orig_set) do
                        if string.match(orig_f, "^" .. mode .. "_%d+$") then
                            mdata.file = RemapSlotFilename(orig_f, target_slot)
                            break
                        end
                    end
                end
            end
        end
    end

    slot_copy.resurrectors = RemapGuidMapKeys(slot_copy.resurrectors, target_slot)
    slot_copy.worldentrances = RemapGuidMapKeys(slot_copy.worldentrances, target_slot)

    if SaveGameIndex and SaveGameIndex.GenerateSaveID then
        slot_copy.save_id = SaveGameIndex:GenerateSaveID(target_slot)
    end

    return slot_copy
end

-- ============================================================================
-- 1. 槽位级「前一次存档点」轮转备份（防残血保存死档循环）
-- ============================================================================

local function GetPrevMetaFilename(slot_num)
    return PREV_META_PREFIX .. tostring(slot_num)
end

function CheckpointManager.ClearRollingPrevForSlot(slot_num, cb)
    if slot_num == nil then
        if cb then cb() end
        return
    end
    local meta_name = GetPrevMetaFilename(slot_num)
    LoadPersistentTable(meta_name, function(meta)
        local to_erase = { meta_name }
        if type(meta) == "table" and type(meta.file_map) == "table" then
            for _, bak_file in pairs(meta.file_map) do
                table.insert(to_erase, bak_file)
            end
        end
        SilentErasePersistentFiles(to_erase, cb)
    end)
end

-- 查询当前槽位的「最近存档点」与「前一次存档点」摘要信息
function CheckpointManager.QuerySlotCheckpoints(slot_num, cb)
    slot_num = slot_num or (SaveGameIndex and SaveGameIndex:GetCurrentSaveSlot()) or 1
    ReadOnDiskSlotData(slot_num, function(disk_slot)
        local latest_info = ExtractSlotSummary(disk_slot)
        local cand = CollectCandidateSlotFiles(disk_slot, slot_num)
        FilterExistingFiles(cand, function(existing_latest)
            local has_latest = (latest_info ~= nil) and (#existing_latest > 0)
            if not CheckpointManager.config.rolling_prev_save then
                if cb then
                    cb({
                        has_latest = has_latest,
                        latest = latest_info,
                        has_prev = false,
                        prev = nil,
                    })
                end
                return
            end

            LoadPersistentTable(GetPrevMetaFilename(slot_num), function(prev_meta)
                local has_prev = false
                local prev_info = nil
                if type(prev_meta) == "table" and type(prev_meta.slot_data) == "table" and type(prev_meta.file_map) == "table" then
                    -- 严格校验 save_id 一致，绝不混入同槽位上一局旧档
                    local cur_save_id = (disk_slot and disk_slot.save_id) or (SaveGameIndex and SaveGameIndex:GetSaveID(slot_num))
                    if cur_save_id == nil or prev_meta.save_id == nil or prev_meta.save_id == cur_save_id then
                        local bak_list = {}
                        for _, bak_f in pairs(prev_meta.file_map) do
                            table.insert(bak_list, bak_f)
                        end
                        FilterExistingFiles(bak_list, function(existing_bak)
                            if #existing_bak > 0 and #existing_bak == #bak_list then
                                has_prev = true
                                prev_info = ExtractSlotSummary(prev_meta.slot_data)
                            end
                            if cb then
                                cb({
                                    has_latest = has_latest,
                                    latest = latest_info,
                                    has_prev = has_prev,
                                    prev = prev_info,
                                })
                            end
                        end)
                        return
                    end
                end
                if cb then
                    cb({
                        has_latest = has_latest,
                        latest = latest_info,
                        has_prev = false,
                        prev = nil,
                    })
                end
            end)
        end)
    end)
end

-- 在 SaveGameIndex:SaveCurrent 覆盖当前存档前，将磁盘上的上一份稳定存档轮转为 prev 备份
function CheckpointManager.RotateCurrentToRollingPrev(slot_num, cb)
    if not CheckpointManager.config.rolling_prev_save or slot_num == nil then
        if cb then cb() end
        return
    end

    ReadOnDiskSlotData(slot_num, function(disk_slot)
        local summary = ExtractSlotSummary(disk_slot)
        if summary == nil then
            if cb then cb() end
            return
        end

        -- 安全门禁：绝不将未结算的跨世界中转态（例如原版已消费 followers/clock_data 但目标世界未落盘）
        -- 写入前一次轮转备份，防止残缺快照污染并覆盖原有的健康历史档
        if IsUnsettledTransitionSlot(disk_slot) then
            if cb then cb() end
            return
        end

        local candidates = CollectCandidateSlotFiles(disk_slot, slot_num)
        FilterExistingFiles(candidates, function(existing_files)
            if #existing_files == 0 then
                if cb then cb() end
                return
            end

            LoadPersistentTable(GetPrevMetaFilename(slot_num), function(old_meta)
                local copy_pairs = {}
                local new_file_map = {}
                local keep_bak_set = {}
                for _, orig_f in ipairs(existing_files) do
                    local bak_f = PREV_FILE_PREFIX .. tostring(slot_num) .. "_" .. orig_f
                    new_file_map[orig_f] = bak_f
                    keep_bak_set[bak_f] = true
                    table.insert(copy_pairs, { src = orig_f, dst = bak_f })
                end

                local stale_baks = {}
                if type(old_meta) == "table" and type(old_meta.file_map) == "table" then
                    for _, old_bak in pairs(old_meta.file_map) do
                        if not keep_bak_set[old_bak] then
                            table.insert(stale_baks, old_bak)
                        end
                    end
                end

                CopyPersistentFileList(copy_pairs, function(ok)
                    if not ok then
                        if cb then cb() end
                        return
                    end
                    local new_meta = {
                        version = 1,
                        slot = slot_num,
                        save_id = summary.save_id or (SaveGameIndex and SaveGameIndex:GetSaveID(slot_num)),
                        day = summary.day,
                        mode = summary.mode,
                        character = summary.character,
                        saved_at = os.time(),
                        slot_data = disk_slot,
                        orig_files = existing_files,
                        file_map = new_file_map,
                    }
                    SilentErasePersistentFiles(stale_baks, function()
                        SavePersistentTable(GetPrevMetaFilename(slot_num), new_meta, function()
                            if cb then cb() end
                        end)
                    end)
                end)
            end)
        end)
    end)
end

-- 将当前槽位的「前一次存档点」恢复写回当前槽位，以便立即重载回退一步
function CheckpointManager.RestoreRollingPrevToSlot(slot_num, cb)
    slot_num = slot_num or (SaveGameIndex and SaveGameIndex:GetCurrentSaveSlot()) or 1
    LoadPersistentTable(GetPrevMetaFilename(slot_num), function(prev_meta)
        if type(prev_meta) ~= "table" or type(prev_meta.slot_data) ~= "table" or type(prev_meta.file_map) ~= "table" then
            if cb then cb(false) end
            return
        end

        -- 先清理当前槽位可能多出来的新子世界文件（例如后一次保存新进了洞穴）
        local cur_slot_data = SaveGameIndex and SaveGameIndex.data and SaveGameIndex.data.slots and SaveGameIndex.data.slots[slot_num]
        local cur_candidates = CollectCandidateSlotFiles(cur_slot_data, slot_num)
        local target_orig_set = {}
        local copy_pairs = {}
        local orig_files = {}

        for orig_f, bak_f in pairs(prev_meta.file_map) do
            local dst_f = RemapSlotFilename(orig_f, slot_num)
            target_orig_set[dst_f] = true
            table.insert(orig_files, orig_f)
            table.insert(copy_pairs, { src = bak_f, dst = dst_f })
        end

        local extra_to_erase = {}
        for _, cf in ipairs(cur_candidates) do
            if not target_orig_set[cf] then
                table.insert(extra_to_erase, cf)
            end
        end

        SilentErasePersistentFiles(extra_to_erase, function()
            CopyPersistentFileList(copy_pairs, function(ok)
                if not ok then
                    if cb then cb(false) end
                    return
                end
                local restored_slot = BuildRemappedSlotData(prev_meta.slot_data, slot_num, orig_files)
                -- 保持原 save_id 不变
                if prev_meta.save_id ~= nil then
                    restored_slot.save_id = prev_meta.save_id
                end
                SaveGameIndex.data.slots[slot_num] = restored_slot
                SaveGameIndex:Save(function()
                    if cb then cb(true) end
                end)
            end)
        end)
    end)
end

-- ============================================================================
-- 2. 停尸间死亡前存档归档与槽位恢复系统
-- ============================================================================

function CheckpointManager.LoadMorgueIndex(force_reload, cb)
    if not force_reload and CheckpointManager._morgue_index_cache ~= nil then
        if cb then cb(CheckpointManager._morgue_index_cache) end
        return
    end
    LoadPersistentTable(MORGUE_INDEX_FILE, function(tbl)
        if type(tbl) ~= "table" or type(tbl.archives) ~= "table" then
            tbl = { version = 1, seq = 0, archives = {} }
        end
        CheckpointManager._morgue_index_cache = tbl
        if cb then cb(tbl) end
    end)
end

function CheckpointManager.SaveMorgueIndex(cb)
    if CheckpointManager._morgue_index_cache == nil then
        if cb then cb(true) end
        return
    end
    SavePersistentTable(MORGUE_INDEX_FILE, CheckpointManager._morgue_index_cache, cb)
end

local function EraseSingleMorgueArchiveFiles(entry, cb)
    if type(entry) ~= "table" then
        if cb then cb() end
        return
    end
    local files = {}
    if type(entry.cur_file_map) == "table" then
        for _, f in pairs(entry.cur_file_map) do
            table.insert(files, f)
        end
    end
    if type(entry.prev_file_map) == "table" then
        for _, f in pairs(entry.prev_file_map) do
            table.insert(files, f)
        end
    end
    SilentErasePersistentFiles(files, cb)
end

-- 删除指定 ID 的停尸间存档备份
function CheckpointManager.DeleteMorgueArchive(archive_id, cb)
    if type(archive_id) ~= "string" or archive_id == "" then
        if cb then cb(false) end
        return
    end
    CheckpointManager.LoadMorgueIndex(false, function(index_tbl)
        local target_entry = nil
        local new_list = {}
        for _, item in ipairs(index_tbl.archives) do
            if item.id == archive_id then
                target_entry = item
            else
                table.insert(new_list, item)
            end
        end
        index_tbl.archives = new_list
        if target_entry == nil then
            if cb then cb(false) end
            return
        end
        EraseSingleMorgueArchiveFiles(target_entry, function()
            CheckpointManager.SaveMorgueIndex(function()
                if cb then cb(true) end
            end)
        end)
    end)
end

-- 按配置上限淘汰最旧的停尸间备份
local function PruneExcessMorgueArchives(index_tbl, max_keep, cb)
    max_keep = tonumber(max_keep) or 10
    if max_keep < 1 then
        max_keep = 1
    end
    local to_remove = {}
    while #index_tbl.archives > max_keep do
        local oldest = table.remove(index_tbl.archives) -- archives 按最新在前排列，末尾为最旧
        table.insert(to_remove, oldest)
    end
    if #to_remove == 0 then
        if cb then cb() end
        return
    end
    local idx = 1
    local function step()
        if idx > #to_remove then
            if cb then cb() end
            return
        end
        local entry = to_remove[idx]
        idx = idx + 1
        EraseSingleMorgueArchiveFiles(entry, step)
    end
    step()
end

-- 在玩家确认「接受死亡」且原版擦除存档之前，归档当前槽位的所有世界文件（含可选前一次备份）
function CheckpointManager.ArchiveSlotForMorgue(slot_num, death_meta, cb)
    if not CheckpointManager.config.morgue_archive_enabled then
        if cb then cb(nil) end
        return
    end
    slot_num = slot_num or (SaveGameIndex and SaveGameIndex:GetCurrentSaveSlot()) or 1

    ReadOnDiskSlotData(slot_num, function(disk_slot)
        local cur_summary = ExtractSlotSummary(disk_slot)
        if cur_summary == nil or cur_summary.mode == "adventure" then
            if cb then cb(nil) end
            return
        end

        local candidates = CollectCandidateSlotFiles(disk_slot, slot_num)
        FilterExistingFiles(candidates, function(existing_cur_files)
            if #existing_cur_files == 0 then
                if cb then cb(nil) end
                return
            end

            CheckpointManager.LoadMorgueIndex(true, function(index_tbl)
                index_tbl.seq = (tonumber(index_tbl.seq) or 0) + 1
                local archive_id = tostring(os.time()) .. "_" .. tostring(index_tbl.seq)

                local copy_pairs = {}
                local cur_file_map = {}
                for _, orig_f in ipairs(existing_cur_files) do
                    local dst_f = MORGUE_FILE_PREFIX .. archive_id .. "_cur_" .. orig_f
                    cur_file_map[orig_f] = dst_f
                    table.insert(copy_pairs, { src = orig_f, dst = dst_f })
                end

                local function finishWithPrev(prev_slot_data, prev_orig_files, prev_file_map, prev_summary)
                    CopyPersistentFileList(copy_pairs, function(ok)
                        if not ok then
                            SilentErasePersistentFiles(cur_file_map, function()
                                if cb then cb(nil) end
                            end)
                            return
                        end

                        local entry = {
                            id = archive_id,
                            created_at = os.time(),
                            orig_slot = slot_num,
                            character = (death_meta and death_meta.character) or cur_summary.character or "wilson",
                            days_survived = (death_meta and death_meta.days_survived) or math.max(0, (cur_summary.day or 1) - 1),
                            killed_by = (death_meta and death_meta.killed_by) or "unknown",
                            world = (death_meta and death_meta.world) or "survival",
                            location = (death_meta and death_meta.location) or "unknown",
                            checkpoint_day = cur_summary.day or 1,
                            checkpoint_mode = cur_summary.mode,
                            checkpoint_mode_label = cur_summary.mode_label,
                            dlc = cur_summary.dlc,
                            cur_slot_data = disk_slot,
                            cur_orig_files = existing_cur_files,
                            cur_file_map = cur_file_map,
                            has_prev = (prev_slot_data ~= nil and prev_file_map ~= nil),
                            prev_day = prev_summary and prev_summary.day or nil,
                            prev_mode = prev_summary and prev_summary.mode or nil,
                            prev_mode_label = prev_summary and prev_summary.mode_label or nil,
                            prev_slot_data = prev_slot_data,
                            prev_orig_files = prev_orig_files,
                            prev_file_map = prev_file_map,
                        }

                        table.insert(index_tbl.archives, 1, entry)
                        PruneExcessMorgueArchives(index_tbl, CheckpointManager.config.max_morgue_archives, function()
                            CheckpointManager.SaveMorgueIndex(function()
                                if cb then cb(archive_id, entry) end
                            end)
                        end)
                    end)
                end

                -- 若当前槽位同时存在同局的前一次轮转备份，一并收入停尸间归档
                if CheckpointManager.config.rolling_prev_save then
                    LoadPersistentTable(GetPrevMetaFilename(slot_num), function(prev_meta)
                        local cur_save_id = cur_summary.save_id or (SaveGameIndex and SaveGameIndex:GetSaveID(slot_num))
                        if type(prev_meta) == "table"
                            and type(prev_meta.slot_data) == "table"
                            and type(prev_meta.file_map) == "table"
                            and (cur_save_id == nil or prev_meta.save_id == nil or prev_meta.save_id == cur_save_id)
                        then
                            local prev_bak_list = {}
                            for _, bf in pairs(prev_meta.file_map) do
                                table.insert(prev_bak_list, bf)
                            end
                            FilterExistingFiles(prev_bak_list, function(existing_prev_baks)
                                if #existing_prev_baks > 0 and #existing_prev_baks == #prev_bak_list then
                                    local prev_file_map = {}
                                    local prev_orig_files = {}
                                    for orig_f, bak_f in pairs(prev_meta.file_map) do
                                        local dst_f = MORGUE_FILE_PREFIX .. archive_id .. "_prev_" .. orig_f
                                        prev_file_map[orig_f] = dst_f
                                        table.insert(prev_orig_files, orig_f)
                                        table.insert(copy_pairs, { src = bak_f, dst = dst_f })
                                    end
                                    local prev_sum = ExtractSlotSummary(prev_meta.slot_data)
                                    finishWithPrev(prev_meta.slot_data, prev_orig_files, prev_file_map, prev_sum)
                                    return
                                end
                                finishWithPrev(nil, nil, nil, nil)
                            end)
                            return
                        end
                        finishWithPrev(nil, nil, nil, nil)
                    end)
                else
                    finishWithPrev(nil, nil, nil, nil)
                end
            end)
        end)
    end)
end

-- 根据 Morgue 行或 archive_id 查找对应的可恢复归档
function CheckpointManager.FindArchiveForMorgueRow(death_row, index_tbl)
    if type(death_row) ~= "table" then
        return nil
    end
    local tbl = index_tbl or CheckpointManager._morgue_index_cache
    if type(tbl) ~= "table" or type(tbl.archives) ~= "table" then
        return nil
    end
    if type(death_row.dc_archive_id) == "string" and death_row.dc_archive_id ~= "" then
        for _, entry in ipairs(tbl.archives) do
            if entry.id == death_row.dc_archive_id then
                return entry
            end
        end
    end
    return nil
end

-- 将停尸间归档恢复到指定的目标存档槽位（use_prev == true 时恢复至前一次存档点）
function CheckpointManager.RestoreMorgueArchiveToSlot(archive_id, target_slot, use_prev, cb)
    if type(archive_id) ~= "string" or type(target_slot) ~= "number" then
        if cb then cb(false, "参数无效") end
        return
    end

    CheckpointManager.LoadMorgueIndex(false, function(index_tbl)
        local entry = nil
        for _, item in ipairs(index_tbl.archives) do
            if item.id == archive_id then
                entry = item
                break
            end
        end
        if entry == nil then
            if cb then cb(false, "未找到该备份记录") end
            return
        end

        local src_slot_data = entry.cur_slot_data
        local src_file_map = entry.cur_file_map
        local src_orig_files = entry.cur_orig_files
        if use_prev and entry.has_prev and type(entry.prev_slot_data) == "table" and type(entry.prev_file_map) == "table" then
            src_slot_data = entry.prev_slot_data
            src_file_map = entry.prev_file_map
            src_orig_files = entry.prev_orig_files
        end

        if type(src_slot_data) ~= "table" or type(src_file_map) ~= "table" then
            if cb then cb(false, "备份存档结构不完整") end
            return
        end

        local function doWriteFiles()
            local copy_pairs = {}
            local orig_list = {}
            for orig_f, arch_f in pairs(src_file_map) do
                local dst_f = RemapSlotFilename(orig_f, target_slot)
                table.insert(orig_list, orig_f)
                table.insert(copy_pairs, { src = arch_f, dst = dst_f })
            end

            CopyPersistentFileList(copy_pairs, function(ok)
                if not ok then
                    if cb then cb(false, "部分存档文件读取失败") end
                    return
                end

                local remapped_slot = BuildRemappedSlotData(src_slot_data, target_slot, src_orig_files or orig_list)
                SaveGameIndex.data.slots[target_slot] = remapped_slot

                -- 若选择恢复最近存档点且该归档同时含有前一次轮转备份，顺带将前一次备份也恢复至目标槽位，进档后依然享有防死档保护
                local function finalizeSaveIndex()
                    CheckpointManager._suppress_save_hook = true
                    local ok_call, err = pcall(function()
                        SaveGameIndex:Save(function()
                            CheckpointManager._suppress_save_hook = false
                            if cb then cb(true) end
                        end)
                    end)
                    if not ok_call then
                        CheckpointManager._suppress_save_hook = false
                        if cb then cb(false, tostring(err)) end
                    end
                end

                if not use_prev and entry.has_prev and type(entry.prev_slot_data) == "table" and type(entry.prev_file_map) == "table" then
                    local prev_pairs = {}
                    local new_prev_map = {}
                    local prev_orig_remapped = {}
                    for orig_f, arch_prev_f in pairs(entry.prev_file_map) do
                        local remapped_orig = RemapSlotFilename(orig_f, target_slot)
                        local dst_prev_f = PREV_FILE_PREFIX .. tostring(target_slot) .. "_" .. remapped_orig
                        new_prev_map[remapped_orig] = dst_prev_f
                        table.insert(prev_orig_remapped, remapped_orig)
                        table.insert(prev_pairs, { src = arch_prev_f, dst = dst_prev_f })
                    end
                    CopyPersistentFileList(prev_pairs, function(prev_ok)
                        if prev_ok then
                            local remapped_prev_slot = BuildRemappedSlotData(entry.prev_slot_data, target_slot, entry.prev_orig_files)
                            remapped_prev_slot.save_id = remapped_slot.save_id
                            local prev_meta = {
                                version = 1,
                                slot = target_slot,
                                save_id = remapped_slot.save_id,
                                day = entry.prev_day or 1,
                                mode = entry.prev_mode or remapped_slot.current_mode,
                                character = entry.character,
                                saved_at = os.time(),
                                slot_data = remapped_prev_slot,
                                orig_files = prev_orig_remapped,
                                file_map = new_prev_map,
                            }
                            SavePersistentTable(GetPrevMetaFilename(target_slot), prev_meta, finalizeSaveIndex)
                        else
                            CheckpointManager.ClearRollingPrevForSlot(target_slot, finalizeSaveIndex)
                        end
                    end)
                else
                    CheckpointManager.ClearRollingPrevForSlot(target_slot, finalizeSaveIndex)
                end
            end)
        end

        -- 如果目标槽位已有存档，先彻底清空目标槽位的所有旧世界文件
        if SaveGameIndex:GetCurrentMode(target_slot) ~= nil then
            SaveGameIndex:DeleteSlot(target_slot, function()
                CheckpointManager.ClearRollingPrevForSlot(target_slot, doWriteFiles)
            end)
        else
            CheckpointManager.ClearRollingPrevForSlot(target_slot, doWriteFiles)
        end
    end)
end

-- 检查并按槽位配置 DLC 开关后直接启动加载指定槽位（严格使用 rawget 探测 DLC 常量，兼容纯净原版）
function CheckpointManager.LaunchRestoredSlot(target_slot)
    local dlc = SaveGameIndex:GetSlotDLC(target_slot) or {}
    local rog_const = rawget(_G, "REIGN_OF_GIANTS")
    local sw_const = rawget(_G, "CAPY_DLC")
    local ham_const = rawget(_G, "PORKLAND_DLC")
    local enable_dlc = rawget(_G, "EnableDLC")
    local disable_dlc = rawget(_G, "DisableDLC")
    local is_installed = rawget(_G, "IsDLCInstalled")

    if is_installed ~= nil then
        if dlc.REIGN_OF_GIANTS and rog_const ~= nil and not is_installed(rog_const) then
            return false, "当前未安装巨人国 (RoG) DLC"
        end
        if dlc.CAPY_DLC and sw_const ~= nil and not is_installed(sw_const) then
            return false, "当前未安装海难 (SW) DLC"
        end
        if dlc.PORKLAND_DLC and ham_const ~= nil and not is_installed(ham_const) then
            return false, "当前未安装哈姆雷特 (Hamlet) DLC"
        end
    end

    if enable_dlc ~= nil and disable_dlc ~= nil then
        if rog_const ~= nil then
            if dlc.REIGN_OF_GIANTS then enable_dlc(rog_const) else disable_dlc(rog_const) end
        end
        if sw_const ~= nil then
            if dlc.CAPY_DLC then enable_dlc(sw_const) else disable_dlc(sw_const) end
        end
        if ham_const ~= nil then
            if dlc.PORKLAND_DLC then enable_dlc(ham_const) else disable_dlc(ham_const) end
        end
    end

    if global_loading_widget then
        global_loading_widget:SetEnabled(true)
    end

    TheFrontEnd:Fade(false, 1, function()
        StartNextInstance({
            reset_action = RESET_ACTION.LOAD_SLOT,
            save_slot = target_slot,
        })
    end)
    return true
end

-- ============================================================================
-- 3. 跨世界落地自动落盘结算（修复原版进出洞穴/远古/火山/跨DLC后切斯特丢物与时钟错位）
-- ============================================================================

function CheckpointManager.ScheduleTransitionSettlement(wilson)
    if wilson == nil or SaveGameIndex == nil or SaveGameIndex.data == nil or SaveGameIndex.data.slots == nil then
        return
    end
    local slot = SaveGameIndex:GetCurrentSaveSlot()
    local slot_data = slot ~= nil and SaveGameIndex.data.slots[slot] or nil
    if not IsUnsettledTransitionSlot(slot_data) then
        return
    end
    if wilson._dc_settlement_scheduled then
        return
    end
    wilson._dc_settlement_scheduled = true

    local function runSettlementSave()
        if not wilson:IsValid() then
            return
        end
        if wilson.components ~= nil and wilson.components.health ~= nil and wilson.components.health:IsDead() then
            return
        end
        if wilson._dc_death_handling or CheckpointManager._save_in_progress then
            return
        end
        -- 若期间已通过手动或自动保存完成落盘，则无需重复写入
        local cur_slot = SaveGameIndex:GetCurrentSaveSlot()
        local cur_slot_data = cur_slot ~= nil and SaveGameIndex.data and SaveGameIndex.data.slots and SaveGameIndex.data.slots[cur_slot] or nil
        if not IsUnsettledTransitionSlot(cur_slot_data) then
            return
        end

        -- 直接保存当前新世界并刷新干净的 saveindex，跳过轮转备份以保留 dc_prev_* 中的上一世界健康档
        CheckpointManager._suppress_save_hook = true
        CheckpointManager._save_in_progress = true
        local ok, err = pcall(function()
            SaveGameIndex:SaveCurrent(function()
                CheckpointManager._suppress_save_hook = false
                CheckpointManager._save_in_progress = false
            end)
        end)
        if not ok then
            CheckpointManager._suppress_save_hook = false
            CheckpointManager._save_in_progress = false
            print("[death_checkpoint] Arrival settlement SaveCurrent failed: " .. tostring(err))
        end
    end

    local settings = rawget(_G, "Settings")
    local is_file_load_resurrect = (type(settings) == "table" and settings.playeranim == "file_load")
        or (wilson.components ~= nil and wilson.components.health ~= nil and wilson.components.health:GetPercent() <= 0)

    local settle_delay = (rawget(_G, "FRAMES") or (1 / 30)) * 2
    if is_file_load_resurrect then
        -- 跨世界复活落地：待复活完成（"resurrect" 事件触发）后再落盘结算
        local settled_after_res = false
        wilson:ListenForEvent("resurrect", function()
            if settled_after_res then
                return
            end
            settled_after_res = true
            wilson:DoTaskInTime(settle_delay, runSettlementSave)
        end)
    else
        -- 常规跨世界传送：取消暂停后的第 2 帧落盘（全部 DoTaskInTime(0) 初始化已执行、切斯特与时钟追赶已就绪、人物处于进洞无敌帧）
        wilson:DoTaskInTime(settle_delay, runSettlementSave)
    end
end

-- ============================================================================
-- 4. 原型级 Hook 安装（SaveIndex 与 PlayerDeaths）
-- ============================================================================

function CheckpointManager.InstallHooks(cfg)
    if type(cfg) == "table" then
        for k, v in pairs(cfg) do
            CheckpointManager.config[k] = v
        end
    end

    if CheckpointManager._hooks_installed then
        return
    end
    CheckpointManager._hooks_installed = true

    -- 1) 原型 Hook SaveIndex：加载期中转包写保护 + 轮转备份上一份存档 + 新开档/手动删档清理旧轮转文件
    local SaveIndexClass = rawget(_G, "SaveIndex")
    if SaveIndexClass ~= nil and not SaveIndexClass._dc_hooked then
        SaveIndexClass._dc_hooked = true

        local old_Save = SaveIndexClass.Save
        if old_Save ~= nil then
            SaveIndexClass.Save = function(self, callback, indexname, isbackup)
                -- 跨世界 PopulateWorld 期间原版 LoadSavedSeasonData/VolcanoData/HoundedData 与 ClearCurrentResurrectors
                -- 会在新世界文件落盘前提前覆写磁盘 saveindex，导致 followers（切斯特等随从）与 clock_data 被抹空。
                -- 在 POPULATING 期间暂缓磁盘写入（保留全部内存更新），交由落地结算 SaveCurrent 统一原子落盘。
                if rawget(_G, "POPULATING") == true
                    and not isbackup
                    and (indexname == nil or indexname == self:GetSaveIndexName())
                then
                    local slot = self.current_slot
                    local slot_data = (slot ~= nil and self.data and self.data.slots) and self.data.slots[slot] or nil
                    if IsUnsettledTransitionSlot(slot_data) then
                        if callback ~= nil then
                            callback()
                        end
                        return
                    end
                end
                return old_Save(self, callback, indexname, isbackup)
            end
        end

        local old_SaveCurrent = SaveIndexClass.SaveCurrent
        SaveIndexClass.SaveCurrent = function(self, onsavedcb, direction, cave_num)
            -- 跨世界复活 ("resurrect") 时玩家已死亡，绝不可覆盖前一次健康存档点
            if CheckpointManager._suppress_save_hook
                or not CheckpointManager.config.rolling_prev_save
                or direction == "resurrect"
            then
                return old_SaveCurrent(self, onsavedcb, direction, cave_num)
            end

            local slot = self.current_slot
            CheckpointManager._save_in_progress = true
            CheckpointManager.RotateCurrentToRollingPrev(slot, function()
                local ok, err = pcall(old_SaveCurrent, self, function(...)
                    CheckpointManager._save_in_progress = false
                    if onsavedcb ~= nil then
                        onsavedcb(...)
                    end
                end, direction, cave_num)
                if not ok then
                    CheckpointManager._save_in_progress = false
                    error(err)
                end
            end)
        end

        local old_StartSurvivalMode = SaveIndexClass.StartSurvivalMode
        if old_StartSurvivalMode ~= nil then
            SaveIndexClass.StartSurvivalMode = function(self, saveslot, character, customoptions, onsavedcb, dlc, startmode)
                local target_slot = saveslot or self.current_slot
                CheckpointManager.ClearRollingPrevForSlot(target_slot, function()
                    old_StartSurvivalMode(self, saveslot, character, customoptions, onsavedcb, dlc, startmode)
                end)
            end
        end

        local old_DeleteSlot = SaveIndexClass.DeleteSlot
        if old_DeleteSlot ~= nil then
            SaveIndexClass.DeleteSlot = function(self, slot, cb, save_options)
                CheckpointManager.ClearRollingPrevForSlot(slot, function()
                    old_DeleteSlot(self, slot, cb, save_options)
                end)
            end
        end
    end

    -- 2) Hook PlayerDeaths (Morgue)：当通过「接受死亡」写入讣告时，自动绑定 dc_archive_id
    local function HookPlayerDeathsClass()
        local PD = rawget(_G, "PlayerDeaths")
        if PD ~= nil and not PD._dc_hooked then
            PD._dc_hooked = true
            local old_OnDeath = PD.OnDeath
            PD.OnDeath = function(self, row)
                if type(row) == "table" and CheckpointManager._pending_morgue_archive_id ~= nil then
                    row.dc_archive_id = CheckpointManager._pending_morgue_archive_id
                    CheckpointManager._pending_morgue_archive_id = nil
                end
                return old_OnDeath(self, row)
            end
        end
    end

    HookPlayerDeathsClass()
end

CheckpointManager.FormatModeLabel = FormatModeLabel
CheckpointManager.IsUnsettledTransitionSlot = IsUnsettledTransitionSlot
CheckpointManager.ExtractSlotSummary = ExtractSlotSummary
CheckpointManager.RemapSlotFilename = RemapSlotFilename

return CheckpointManager

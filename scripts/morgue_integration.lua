-- ============================================================================
-- MorgueIntegration: 增强原版停尸间界面 (MorgueScreen)
-- 功能：
--   1. 在讣告表格右侧扩展「存档」状态列（有备份显示可点击「恢复」，旧记录显示「无备份」）
--   2. 在原版停尸间右侧空白区域增设「停尸间存档恢复」详情与操作面板
--   3. 支持「全部讣告 / 可恢复备份(N)」视图切换（即使低天数死亡未进原版前40榜也可随时恢复）
-- ============================================================================

local Widget = require "widgets/widget"
local Image = require "widgets/image"
local Text = require "widgets/text"
local PopupDialogScreen = require "screens/popupdialog"
local Levels = require "map/levels"
local CheckpointManager = require "checkpoint_manager"
local DCStyledButton = require "widgets/dc_styled_button"
local MorgueRestoreDialog = require "screens/morgue_restore_dialog"

local MorgueIntegration = {}

local CONTROLS_PER_SCREEN = 8
local ROW_SPACING = 52

-- 适配 711px 宽的 panel_obituaries.tex（中心左移后为第 5 列「存档」留出充裕空间，且绝不触碰 +360 处的翻页箭头）
local COL_X = {
    DAYS_LIVED = -18,
    DECEASED = 88,
    CAUSE = 232,
    MODE = 382,
    ARCHIVE = 502,
}

local MODE_CN = {
    survival = "地表世界",
    cave = "洞穴/远古",
    shipwrecked = "海难世界",
    volcano = "火山内部",
    porkland = "哈姆雷特",
}

local function TitleCaseHelper(first, rest)
    return string.upper(first) .. string.lower(rest)
end

local function FormatCauseString(character, raw_cause)
    local killed_by = type(raw_cause) == "string" and string.lower(raw_cause) or "unknown"
    if killed_by == "nil" then
        if character == "waxwell" then
            killed_by = "charlie"
        else
            killed_by = "darkness"
        end
    elseif killed_by == "unknown" then
        killed_by = "shenanigans"
    elseif killed_by == "moose" then
        killed_by = "moose1"
    end
    local names = rawget(_G, "STRINGS") and STRINGS.NAMES
    local res = (type(names) == "table" and (names[string.upper(killed_by)] or names.SHENANIGANS)) or tostring(raw_cause or "未知")
    return string.gsub(res, "(%a)([%w_']*)", TitleCaseHelper)
end

local function FormatWorldTypeString(world_id, fallback_mode)
    local level_types = rawget(_G, "STRINGS") and STRINGS.UI and STRINGS.UI.MORGUESCREEN and STRINGS.UI.MORGUESCREEN.LEVELTYPE
    if Levels and Levels.GetTypeForLevelID and type(level_types) == "table" and world_id ~= nil then
        local ltype = Levels.GetTypeForLevelID(world_id)
        if ltype ~= nil and level_types[ltype] ~= nil then
            return level_types[ltype]
        end
    end
    return MODE_CN[fallback_mode or "survival"] or tostring(fallback_mode or "生存")
end

local function GetCharacterDisplayName(char)
    local c = type(char) == "string" and string.lower(char) or "wilson"
    if c == "maxwell" then
        c = "waxwell"
    end
    local char_names = rawget(_G, "STRINGS") and STRINGS.CHARACTER_NAMES
    if type(char_names) == "table" and type(char_names[c]) == "string" then
        return char_names[c]
    end
    return tostring(char)
end

local function ResolvePortrait(char_raw)
    local character = type(char_raw) == "string" and string.lower(char_raw) or "wilson"
    if character == "maxwell" then
        character = "waxwell"
    end
    local mod_chars = rawget(_G, "MODCHARACTERLIST")
    local is_mod = type(mod_chars) == "table" and table.contains(mod_chars, character)
    local atlas = is_mod and ("images/saveslot_portraits/" .. character .. ".xml") or "images/saveslot_portraits.xml"
    local active = GetActiveCharacterList and GetActiveCharacterList() or nil
    if type(active) == "table" and not table.contains(active, character) then
        character = "random"
        atlas = "images/saveslot_portraits.xml"
    end
    return character, atlas, character .. ".tex"
end

function MorgueIntegration.EnhanceMorgueScreen(screen)
    if screen == nil or screen._dc_enhanced or screen.obits_panel == nil or screen.root == nil then
        return
    end
    screen._dc_enhanced = true
    screen._dc_filter_archives_only = false
    screen._dc_selected_idx = 1

    -- 1. 调整表头列坐标并新增第 5 列「存档」标题（跳过 PS4 日文特殊布局以免错位）
    if not (JapaneseOnPS4 and JapaneseOnPS4()) and screen.obits_titles ~= nil then
        if screen.DAYS_LIVED then screen.DAYS_LIVED:SetPosition(COL_X.DAYS_LIVED, 0, 0) end
        if screen.DECEASED then screen.DECEASED:SetPosition(COL_X.DECEASED, 0, 0) end
        if screen.CAUSE then screen.CAUSE:SetPosition(COL_X.CAUSE, 0, 0) end
        if screen.MODE then screen.MODE:SetPosition(COL_X.MODE, 0, 0) end

        screen._dc_archive_col_title = screen.obits_titles:AddChild(Text(TITLEFONT, 35))
        screen._dc_archive_col_title:SetHAlign(ANCHOR_MIDDLE)
        screen._dc_archive_col_title:SetPosition(COL_X.ARCHIVE, 0, 0)
        screen._dc_archive_col_title:SetRegionSize(140, 70)
        screen._dc_archive_col_title:SetString("存档")
        screen._dc_archive_col_title:SetColour(177 / 255, 154 / 255, 120 / 255, 1)
    end

    -- 2. 在右侧空白区（OK_button 上方）构建「停尸间存档恢复」详情侧栏
    local side_x = 412
    local side_y = 42
    local side_w = 276
    local side_h = 416

    local side = screen.root:AddChild(Widget("DCMorgueSidePanel"))
    side:SetPosition(side_x, side_y, 0)
    screen._dc_side = side

    local shadow = side:AddChild(Image("images/global.xml", "square.tex"))
    shadow:SetSize(side_w + 10, side_h + 10)
    shadow:SetPosition(4, -4, 0)
    shadow:SetTint(0, 0, 0, 0.45)
    shadow:SetClickable(false)

    local border = side:AddChild(Image("images/global.xml", "square.tex"))
    border:SetSize(side_w + 4, side_h + 4)
    border:SetTint(146 / 255, 118 / 255, 80 / 255, 0.94)
    border:SetClickable(false)

    local bg = side:AddChild(Image("images/global.xml", "square.tex"))
    bg:SetSize(side_w, side_h)
    bg:SetTint(28 / 255, 22 / 255, 17 / 255, 0.95)
    bg:SetClickable(false)

    local st_y = side_h * 0.5

    local side_title = side:AddChild(Text(TITLEFONT, 30))
    side_title:SetString("停尸间存档恢复")
    side_title:SetColour(242 / 255, 218 / 255, 170 / 255, 1)
    side_title:SetPosition(0, st_y - 26, 0)
    side_title:SetRegionSize(side_w - 24, 34)
    side_title:SetHAlign(ANCHOR_MIDDLE)

    screen._dc_filter_btn = side:AddChild(DCStyledButton(side_w - 28, 34, "视图：全部讣告", nil, "neutral", function()
        screen._dc_filter_archives_only = not screen._dc_filter_archives_only
        screen.control_offset = 0
        screen._dc_selected_idx = 1
        screen:_DCRebuildDataSource()
        screen:RefreshControls()
    end))
    screen._dc_filter_btn:SetContent("视图：全部讣告", nil, 18)
    screen._dc_filter_btn:SetButtonPosition(0, st_y - 64, 0)

    local div = side:AddChild(Image("images/global.xml", "square.tex"))
    div:SetSize(side_w - 28, 2)
    div:SetPosition(0, st_y - 90, 0)
    div:SetTint(146 / 255, 118 / 255, 80 / 255, 0.5)
    div:SetClickable(false)

    screen._dc_detail_title = side:AddChild(Text(UIFONT, 22))
    screen._dc_detail_title:SetColour(244 / 255, 226 / 255, 186 / 255, 1)
    screen._dc_detail_title:SetPosition(0, st_y - 118, 0)
    screen._dc_detail_title:SetRegionSize(side_w - 28, 28)
    screen._dc_detail_title:SetHAlign(ANCHOR_MIDDLE)

    screen._dc_detail_body = side:AddChild(Text(UIFONT, 18))
    screen._dc_detail_body:SetColour(196 / 255, 178 / 255, 146 / 255, 1)
    screen._dc_detail_body:SetPosition(0, st_y - 204, 0)
    screen._dc_detail_body:EnableWordWrap(true)
    screen._dc_detail_body:SetRegionSize(side_w - 30, 136)
    screen._dc_detail_body:SetHAlign(ANCHOR_MIDDLE)
    screen._dc_detail_body:SetVAlign(ANCHOR_MIDDLE)

    screen._dc_restore_btn = side:AddChild(DCStyledButton(side_w - 32, 44, "恢复该存档...", nil, "primary", function()
        local row = screen.mogue and screen.mogue[screen._dc_selected_idx] or nil
        local arch = row and row._dc_archive or nil
        if arch ~= nil then
            screen:_DCOpenRestoreDialog(arch)
        end
    end))
    screen._dc_restore_btn:SetButtonPosition(0, -side_h * 0.5 + 88, 0)

    screen._dc_delete_bak_btn = side:AddChild(DCStyledButton(side_w - 32, 36, "删除此存档备份", nil, "danger", function()
        local row = screen.mogue and screen.mogue[screen._dc_selected_idx] or nil
        local arch = row and row._dc_archive or nil
        if arch ~= nil then
            TheFrontEnd:PushScreen(PopupDialogScreen(
                "确认删除该备份？",
                "删除后将仅保留停尸间文字讣告，无法再恢复该局的世界存档。",
                {
                    {
                        text = "确认删除",
                        cb = function()
                            TheFrontEnd:PopScreen()
                            CheckpointManager.DeleteMorgueArchive(arch.id, function()
                                screen:_DCRebuildDataSource()
                                screen:RefreshControls()
                            end)
                        end,
                    },
                    {
                        text = "取消",
                        cb = function()
                            TheFrontEnd:PopScreen()
                        end,
                    },
                }
            ))
        end
    end))
    screen._dc_delete_bak_btn:SetContent("删除此存档备份", nil, 18)
    screen._dc_delete_bak_btn:SetButtonPosition(0, -side_h * 0.5 + 38, 0)

    -- 3. 构建数据源与打开槽位选择弹窗的方法
    function screen:_DCOpenRestoreDialog(archive_entry)
        if archive_entry == nil then
            return
        end
        TheFrontEnd:PushScreen(MorgueRestoreDialog(archive_entry, function()
            screen:_DCRebuildDataSource()
            screen:RefreshControls()
        end))
    end

    function screen:_DCRebuildDataSource()
        local index_tbl = CheckpointManager._morgue_index_cache or { archives = {} }
        local arch_count = #(index_tbl.archives or {})

        if self._dc_filter_archives_only then
            self._dc_filter_btn:SetContent(string.format("视图：仅可恢复备份 (%d)", arch_count), nil, 18)
            self._dc_filter_btn:SetTheme("secondary")
            local rows = {}
            for _, entry in ipairs(index_tbl.archives or {}) do
                table.insert(rows, {
                    days_survived = entry.days_survived or 0,
                    character = entry.character or "wilson",
                    killed_by = entry.killed_by or "unknown",
                    world = entry.world or "survival",
                    location = entry.location or "unknown",
                    dc_archive_id = entry.id,
                    _dc_archive = entry,
                })
            end
            self.mogue = rows
        else
            self._dc_filter_btn:SetContent(string.format("视图：全部讣告 (含备份 %d)", arch_count), nil, 18)
            self._dc_filter_btn:SetTheme("neutral")
            local raw_rows = Morgue:GetRows() or {}
            local rows = {}
            for _, r in ipairs(raw_rows) do
                local copy_r = {}
                for k, v in pairs(r) do
                    copy_r[k] = v
                end
                copy_r._dc_archive = CheckpointManager.FindArchiveForMorgueRow(r, index_tbl)
                table.insert(rows, copy_r)
            end
            self.mogue = rows
        end

        if #self.mogue == 0 then
            self._dc_selected_idx = 0
        elseif self._dc_selected_idx < 1 or self._dc_selected_idx > #self.mogue then
            -- 优先默认选中当前列表第一条有备份的记录
            self._dc_selected_idx = 1
            for i, r in ipairs(self.mogue) do
                if r._dc_archive ~= nil then
                    self._dc_selected_idx = i
                    self.control_offset = math.floor((i - 1) / CONTROLS_PER_SCREEN) * CONTROLS_PER_SCREEN
                    break
                end
            end
        end

        if self.up_button then
            if self.control_offset > 0 then self.up_button:Show() else self.up_button:Hide() end
        end
        if self.down_button then
            if self.control_offset + CONTROLS_PER_SCREEN < #self.mogue then self.down_button:Show() else self.down_button:Hide() end
        end
    end

    function screen:_DCUpdateSidePanel()
        local row = self.mogue and self.mogue[self._dc_selected_idx] or nil
        if row == nil then
            self._dc_detail_title:SetString("暂无记录")
            if self._dc_filter_archives_only then
                self._dc_detail_body:SetString("当前尚无已归档的死亡存档。\n\n启用本 Mod 后，当角色死亡并选择「接受死亡」时，系统会自动在此处为您保留死亡前的完整世界备份。")
            else
                self._dc_detail_body:SetString("停尸间目前还没有任何死亡记录。")
            end
            self._dc_restore_btn:Disable()
            self._dc_delete_bak_btn:Hide()
            return
        end

        local char_cn = GetCharacterDisplayName(row.character)
        local cause_str = FormatCauseString(string.lower(row.character or "wilson"), row.killed_by)
        self._dc_detail_title:SetString(string.format("%s · 存活 %s 天", char_cn, tostring(row.days_survived or 0)))

        local arch = row._dc_archive
        if arch ~= nil then
            local mode_cn = arch.checkpoint_mode_label
                or MODE_CN[arch.checkpoint_mode or "survival"]
                or tostring(arch.checkpoint_mode or "生存")
            local prev_mode_cn = arch.prev_mode_label
                or (arch.prev_mode and MODE_CN[arch.prev_mode])
                or nil
            local extra_prev = arch.has_prev
                and string.format(
                    "\n防死档前次备份：%s第 %d 天",
                    prev_mode_cn and (prev_mode_cn .. " · ") or "",
                    arch.prev_day or 1
                )
                or ""
            self._dc_detail_body:SetString(string.format(
                "死因：%s\n所在世界：%s\n死亡前存档点：第 %d 天%s\n\n点击下方按钮可恢复至任意槽位！",
                cause_str,
                mode_cn,
                arch.checkpoint_day or 1,
                extra_prev
            ))
            self._dc_restore_btn:SetContent("恢复该存档...", nil, 22)
            self._dc_restore_btn:SetTheme("primary")
            self._dc_restore_btn:Enable()
            self._dc_delete_bak_btn:Show()
            self._dc_delete_bak_btn:Enable()
        else
            self._dc_detail_body:SetString(string.format(
                "死因：%s\n状态：无存档备份\n\n说明：该记录产生于启用本 Mod 之前（或已手动删除备份），原版已在死亡时擦除了底层存档文件。",
                cause_str
            ))
            self._dc_restore_btn:SetContent("无可用存档备份", nil, 20)
            self._dc_restore_btn:Disable()
            self._dc_delete_bak_btn:Hide()
        end
    end

    -- 4. 接管 RefreshControls 以渲染可点击选中行与第 5 列「恢复 / 无备份」按钮
    local orig_RefreshControls = screen.RefreshControls
    screen.RefreshControls = function(self)
        if JapaneseOnPS4 and JapaneseOnPS4() then
            orig_RefreshControls(self)
            self:_DCUpdateSidePanel()
            return
        end

        for _, v in pairs(self.list_widgets) do
            if v.root then
                v.root:Kill()
            end
        end
        self.list_widgets = {}

        if self.mogue and #self.mogue > 0 then
            local page_first = self.control_offset + 1
            local page_last = math.min(#self.mogue, self.control_offset + CONTROLS_PER_SCREEN)
            if self._dc_selected_idx < page_first or self._dc_selected_idx > page_last then
                self._dc_selected_idx = page_first
            end
        end

        local font_size = 33
        local portrait_scale = 0.44

        for k = 1, CONTROLS_PER_SCREEN do
            local idx = self.control_offset + k
            local death = self.mogue and self.mogue[idx] or nil
            if death ~= nil then
                local group = self.obits_rows:AddChild(Widget("control"))
                local is_sel = (idx == self._dc_selected_idx)

                -- 整行点击热区与高亮底条（居中于 obits_panel，即相对 column_offsets_x_pos 偏移 +230.4）
                local row_center_x = 230
                local row_hit = group:AddChild(DCStyledButton(
                    656,
                    46,
                    "",
                    nil,
                    is_sel and "primary" or "neutral",
                    function()
                        self._dc_selected_idx = idx
                        self:RefreshControls()
                    end
                ))
                row_hit:SetButtonPosition(row_center_x, 0, 0)
                row_hit.border:SetTint(
                    162 / 255,
                    130 / 255,
                    84 / 255,
                    is_sel and 0.65 or 0.0
                )
                row_hit.bg:SetTint(
                    is_sel and (90 / 255) or 0,
                    is_sel and (70 / 255) or 0,
                    is_sel and (40 / 255) or 0,
                    is_sel and 0.35 or 0.01
                )

                local days_txt = group:AddChild(Text(TITLEFONT, font_size))
                days_txt:SetHAlign(ANCHOR_MIDDLE)
                days_txt:SetPosition(COL_X.DAYS_LIVED, 0, 0)
                days_txt:SetRegionSize(120, 52)
                days_txt:SetString(tostring(death.days_survived or "?"))
                days_txt:SetClickable(false)

                local deceased = group:AddChild(Widget("DECEASED"))
                deceased:SetPosition(COL_X.DECEASED, 0, 0)
                deceased.portraitbg = deceased:AddChild(Image("images/saveslot_portraits.xml", "background.tex"))
                deceased.portraitbg:SetScale(portrait_scale, portrait_scale, 1)
                deceased.portraitbg:SetClickable(false)
                deceased.base = deceased:AddChild(Widget("base"))
                local char_norm, p_atlas, p_tex = ResolvePortrait(death.character)
                deceased.portrait = deceased.base:AddChild(Image(p_atlas, p_tex))
                deceased.portrait:SetScale(portrait_scale, portrait_scale, 1)
                deceased.portrait:SetClickable(false)

                local cause_txt = group:AddChild(Text(TITLEFONT, 30))
                cause_txt:SetHAlign(ANCHOR_MIDDLE)
                cause_txt:SetPosition(COL_X.CAUSE, 0, 0)
                cause_txt:SetRegionSize(180, 52)
                cause_txt:SetString(FormatCauseString(char_norm, death.killed_by))
                cause_txt:SetClickable(false)

                local mode_txt = group:AddChild(Text(TITLEFONT, 30))
                mode_txt:SetHAlign(ANCHOR_MIDDLE)
                mode_txt:SetPosition(COL_X.MODE, 0, 0)
                mode_txt:SetRegionSize(150, 52)
                mode_txt:SetString(FormatWorldTypeString(death.world, death._dc_archive and death._dc_archive.checkpoint_mode))
                mode_txt:SetClickable(false)

                if death._dc_archive ~= nil then
                    local arch_ref = death._dc_archive
                    local act_btn = group:AddChild(DCStyledButton(78, 32, "恢复", nil, "secondary", function()
                        self._dc_selected_idx = idx
                        self:RefreshControls()
                        self:_DCOpenRestoreDialog(arch_ref)
                    end))
                    act_btn:SetContent("恢复", nil, 19)
                    act_btn:SetButtonPosition(COL_X.ARCHIVE, 0, 0)
                else
                    local no_bak = group:AddChild(Text(UIFONT, 18))
                    no_bak:SetHAlign(ANCHOR_MIDDLE)
                    no_bak:SetPosition(COL_X.ARCHIVE, 0, 0)
                    no_bak:SetRegionSize(90, 40)
                    no_bak:SetString("无备份")
                    no_bak:SetColour(138 / 255, 126 / 255, 108 / 255, 0.75)
                    no_bak:SetClickable(false)
                end

                group:SetPosition(0, (CONTROLS_PER_SCREEN - 1) * ROW_SPACING * 0.5 - (k - 1) * ROW_SPACING - 10, 0)
                table.insert(self.list_widgets, { root = group, id = idx })
            end
        end

        self:_DCUpdateSidePanel()
    end

    -- 5. 加载停尸间备份索引并刷新界面
    CheckpointManager.LoadMorgueIndex(true, function()
        screen:_DCRebuildDataSource()
        screen:RefreshControls()
    end)
end

return MorgueIntegration

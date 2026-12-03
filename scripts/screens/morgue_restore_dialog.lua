-- ============================================================================
-- MorgueRestoreDialog: 停尸间存档恢复槽位选择弹窗
-- 支持：
--   - 若归档同时含「死亡前最近存档点」与「前一次防死档备份」，可自由切换恢复时间点
--   - 自动高亮并默认选中第一个空闲存档槽位；支持超过 5 槽位的扩容读档页翻页
--   - 选择已有存档的槽位时强制二次确认，防止误覆盖正常游玩中的存档
--   - 支持「恢复并立即进入」或「仅恢复至槽位（返回读档列表查看）」
-- ============================================================================

local Screen = require "widgets/screen"
local Widget = require "widgets/widget"
local Image = require "widgets/image"
local Text = require "widgets/text"
local PopupDialogScreen = require "screens/popupdialog"
local CheckpointManager = require "checkpoint_manager"
local DCStyledButton = require "widgets/dc_styled_button"

local PANEL_W = 540
local PANEL_H = 510
local SLOTS_PER_PAGE = 5

local MODE_CN = {
    survival = "生存",
    cave = "洞穴",
    shipwrecked = "海难",
    volcano = "火山",
    porkland = "哈姆雷特",
    adventure = "冒险",
}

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

local MorgueRestoreDialog = Class(Screen, function(self, archive_entry, on_restored_cb)
    Screen._ctor(self, "MorgueRestoreDialog")

    self.entry = archive_entry or {}
    self.on_restored_cb = on_restored_cb
    self.use_prev = false
    self.busy = false

    local total_slots = tonumber(rawget(_G, "NUM_SAVE_SLOTS")) or 5
    if total_slots < 1 then
        total_slots = 5
    end
    self.total_slots = total_slots
    self.page_offset = 0

    -- 默认自动定位第一个空闲槽位
    self.selected_slot = 1
    for s = 1, total_slots do
        if SaveGameIndex:GetCurrentMode(s) == nil then
            self.selected_slot = s
            break
        end
    end
    self.page_offset = math.floor((self.selected_slot - 1) / SLOTS_PER_PAGE) * SLOTS_PER_PAGE

    self.black = self:AddChild(Image("images/global.xml", "square.tex"))
    self.black:SetVRegPoint(ANCHOR_MIDDLE)
    self.black:SetHRegPoint(ANCHOR_MIDDLE)
    self.black:SetVAnchor(ANCHOR_MIDDLE)
    self.black:SetHAnchor(ANCHOR_MIDDLE)
    self.black:SetScaleMode(SCALEMODE_FILLSCREEN)
    self.black:SetTint(0, 0, 0, 0.78)

    self.proot = self:AddChild(Widget("ROOT"))
    self.proot:SetVAnchor(ANCHOR_MIDDLE)
    self.proot:SetHAnchor(ANCHOR_MIDDLE)
    self.proot:SetPosition(0, 0, 0)
    self.proot:SetScaleMode(SCALEMODE_PROPORTIONAL)

    self.shadow = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.shadow:SetSize(PANEL_W + 14, PANEL_H + 14)
    self.shadow:SetPosition(5, -5, 0)
    self.shadow:SetTint(0, 0, 0, 0.55)
    self.shadow:SetClickable(false)

    self.border = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.border:SetSize(PANEL_W + 4, PANEL_H + 4)
    self.border:SetTint(162 / 255, 130 / 255, 84 / 255, 0.96)
    self.border:SetClickable(false)

    self.bg = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.bg:SetSize(PANEL_W, PANEL_H)
    self.bg:SetTint(26 / 255, 20 / 255, 16 / 255, 0.97)
    self.bg:SetClickable(false)

    local top_y = PANEL_H * 0.5

    self.title = self.proot:AddChild(Text(TITLEFONT, 36))
    self.title:SetString("恢复停尸间存档")
    self.title:SetColour(246 / 255, 222 / 255, 174 / 255, 1)
    self.title:SetPosition(0, top_y - 30, 0)
    self.title:SetRegionSize(PANEL_W - 40, 42)
    self.title:SetHAlign(ANCHOR_MIDDLE)

    local char_cn = GetCharacterDisplayName(self.entry.character)
    local mode_cn = self.entry.checkpoint_mode_label
        or MODE_CN[self.entry.checkpoint_mode or "survival"]
        or tostring(self.entry.checkpoint_mode or "生存")
    self.summary = self.proot:AddChild(Text(UIFONT, 20))
    self.summary:SetString(string.format(
        "角色：%s   ·   存活：%s 天   ·   模式：%s",
        char_cn,
        tostring(self.entry.days_survived or 0),
        mode_cn
    ))
    self.summary:SetColour(198 / 255, 178 / 255, 142 / 255, 1)
    self.summary:SetPosition(0, top_y - 62, 0)
    self.summary:SetRegionSize(PANEL_W - 40, 26)
    self.summary:SetHAlign(ANCHOR_MIDDLE)

    -- 存档时间点选择（最近存档点 vs 前一次防死档备份）
    local cp_y = top_y - 102
    local cur_day = self.entry.checkpoint_day or 1
    if self.entry.has_prev then
        local prev_day = self.entry.prev_day or 1
        self.cur_cp_btn = self.proot:AddChild(DCStyledButton(236, 38, "", nil, "primary", function()
            self.use_prev = false
            self:RefreshCheckpointPointTabs()
        end))
        self.cur_cp_btn:SetButtonPosition(-124, cp_y, 0)

        self.prev_cp_btn = self.proot:AddChild(DCStyledButton(236, 38, "", nil, "neutral", function()
            self.use_prev = true
            self:RefreshCheckpointPointTabs()
        end))
        self.prev_cp_btn:SetButtonPosition(124, cp_y, 0)

        self.cur_cp_day = cur_day
        self.prev_cp_day = prev_day
        self:RefreshCheckpointPointTabs()
    else
        self.single_cp_note = self.proot:AddChild(Text(UIFONT, 19))
        self.single_cp_note:SetString(string.format("将恢复至死亡前的最近存档点（第 %d 天）", cur_day))
        self.single_cp_note:SetColour(226 / 255, 206 / 255, 162 / 255, 1)
        self.single_cp_note:SetPosition(0, cp_y, 0)
        self.single_cp_note:SetRegionSize(PANEL_W - 40, 26)
        self.single_cp_note:SetHAlign(ANCHOR_MIDDLE)
    end

    self.divider = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.divider:SetSize(PANEL_W - 36, 2)
    self.divider:SetPosition(0, top_y - 130, 0)
    self.divider:SetTint(146 / 255, 118 / 255, 80 / 255, 0.55)
    self.divider:SetClickable(false)

    self.slot_header = self.proot:AddChild(Text(UIFONT, 19))
    self.slot_header:SetString("请选择要写入的目标存档槽位：")
    self.slot_header:SetColour(192 / 255, 174 / 255, 142 / 255, 1)
    self.slot_header:SetPosition(0, top_y - 150, 0)
    self.slot_header:SetRegionSize(PANEL_W - 60, 24)
    self.slot_header:SetHAlign(ANCHOR_LEFT)

    if total_slots > SLOTS_PER_PAGE then
        self.prev_page_btn = self.proot:AddChild(DCStyledButton(68, 26, "上一页", nil, "neutral", function()
            if self.page_offset >= SLOTS_PER_PAGE then
                self.page_offset = self.page_offset - SLOTS_PER_PAGE
                self:RefreshSlotRows()
            end
        end))
        self.prev_page_btn:SetContent("上一页", nil, 17)
        self.prev_page_btn:SetButtonPosition(PANEL_W * 0.5 - 114, top_y - 150, 0)

        self.next_page_btn = self.proot:AddChild(DCStyledButton(68, 26, "下一页", nil, "neutral", function()
            if self.page_offset + SLOTS_PER_PAGE < self.total_slots then
                self.page_offset = self.page_offset + SLOTS_PER_PAGE
                self:RefreshSlotRows()
            end
        end))
        self.next_page_btn:SetContent("下一页", nil, 17)
        self.next_page_btn:SetButtonPosition(PANEL_W * 0.5 - 40, top_y - 150, 0)
    end

    self.slot_container = self.proot:AddChild(Widget("SlotRows"))
    self.slot_buttons = {}
    self:RefreshSlotRows()

    -- 底部操作栏
    local bot_y = -PANEL_H * 0.5 + 38
    self.play_btn = self.proot:AddChild(DCStyledButton(176, 46, "恢复并立即进入", nil, "primary", function()
        self:ConfirmAndExecuteRestore(true)
    end))
    self.play_btn:SetButtonPosition(-164, bot_y, 0)

    self.restore_only_btn = self.proot:AddChild(DCStyledButton(168, 46, "仅恢复至槽位", nil, "secondary", function()
        self:ConfirmAndExecuteRestore(false)
    end))
    self.restore_only_btn:SetButtonPosition(18, bot_y, 0)

    self.cancel_btn = self.proot:AddChild(DCStyledButton(116, 46, "取消", nil, "neutral", function()
        if not self.busy then
            TheFrontEnd:PopScreen(self)
        end
    end))
    self.cancel_btn:SetButtonPosition(172, bot_y, 0)

    self.default_focus = self.play_btn
end)

function MorgueRestoreDialog:RefreshCheckpointPointTabs()
    if self.cur_cp_btn == nil or self.prev_cp_btn == nil then
        return
    end
    if not self.use_prev then
        self.cur_cp_btn:SetContent("● 最近存档点 (第 " .. tostring(self.cur_cp_day) .. " 天)", nil, 19)
        self.cur_cp_btn:SetTheme("primary")
        self.prev_cp_btn:SetContent("○ 前一次备份 (第 " .. tostring(self.prev_cp_day) .. " 天)", nil, 19)
        self.prev_cp_btn:SetTheme("neutral")
    else
        self.cur_cp_btn:SetContent("○ 最近存档点 (第 " .. tostring(self.cur_cp_day) .. " 天)", nil, 19)
        self.cur_cp_btn:SetTheme("neutral")
        self.prev_cp_btn:SetContent("● 前一次备份 (第 " .. tostring(self.prev_cp_day) .. " 天)", nil, 19)
        self.prev_cp_btn:SetTheme("secondary")
    end
end

function MorgueRestoreDialog:RefreshSlotRows()
    for _, btn in ipairs(self.slot_buttons) do
        btn:Kill()
    end
    self.slot_buttons = {}

    local top_y = PANEL_H * 0.5
    local start_y = top_y - 190
    local row_h = 44
    local row_gap = 8
    local end_slot = math.min(self.page_offset + SLOTS_PER_PAGE, self.total_slots)

    for idx = self.page_offset + 1, end_slot do
        local row_i = idx - self.page_offset
        local ry = start_y - (row_i - 1) * (row_h + row_gap)
        local mode = SaveGameIndex:GetCurrentMode(idx)
        local is_selected = (self.selected_slot == idx)
        local prefix = is_selected and "▶ " or "   "
        local label = ""
        local theme = "neutral"

        if mode == nil then
            label = string.format("%s存档槽位 %d   —   [ 空闲槽位 · 推荐 ]", prefix, idx)
            theme = is_selected and "primary" or "secondary"
        else
            local s_char = GetCharacterDisplayName(SaveGameIndex:GetSlotCharacter(idx))
            local s_day = SaveGameIndex:GetSlotDay(idx) or 1
            local s_mode = MODE_CN[mode] or tostring(mode)
            label = string.format("%s存档槽位 %d   —   已有存档：%s · %s 第 %d 天 (覆盖)", prefix, idx, s_char, s_mode, s_day)
            theme = is_selected and "danger" or "neutral"
        end

        local slot_num = idx
        local sbtn = self.slot_container:AddChild(DCStyledButton(PANEL_W - 48, row_h, label, nil, theme, function()
            self.selected_slot = slot_num
            self:RefreshSlotRows()
        end))
        sbtn:SetContent(label, nil, 20)
        sbtn:SetButtonPosition(0, ry, 0)
        table.insert(self.slot_buttons, sbtn)
    end

    if self.prev_page_btn ~= nil then
        if self.page_offset > 0 then self.prev_page_btn:Enable() else self.prev_page_btn:Disable() end
    end
    if self.next_page_btn ~= nil then
        if self.page_offset + SLOTS_PER_PAGE < self.total_slots then self.next_page_btn:Enable() else self.next_page_btn:Disable() end
    end
end

function MorgueRestoreDialog:DoRestoreNow(launch_immediately)
    if self.busy then
        return
    end
    self.busy = true

    local target_slot = self.selected_slot
    CheckpointManager.RestoreMorgueArchiveToSlot(self.entry.id, target_slot, self.use_prev, function(ok, err_msg)
        self.busy = false
        if not ok then
            TheFrontEnd:PushScreen(PopupDialogScreen(
                "恢复失败",
                tostring(err_msg or "无法读取停尸间备份文件。"),
                { { text = "确定", cb = function() TheFrontEnd:PopScreen() end } }
            ))
            return
        end

        TheFrontEnd:PopScreen(self)
        if self.on_restored_cb ~= nil then
            self.on_restored_cb(target_slot, launch_immediately)
        end

        if launch_immediately then
            local launched, dlc_err = CheckpointManager.LaunchRestoredSlot(target_slot)
            if not launched then
                TheFrontEnd:PushScreen(PopupDialogScreen(
                    "已恢复至槽位 " .. tostring(target_slot),
                    tostring(dlc_err or "存档已写入槽位，但当前无法直接启动，请返回读档界面查看。"),
                    { { text = "确定", cb = function() TheFrontEnd:PopScreen() end } }
                ))
            end
        else
            TheFrontEnd:PushScreen(PopupDialogScreen(
                "存档恢复成功",
                string.format("已将该世界恢复至【存档槽位 %d】。\n返回读档列表即可直接选择该槽位继续游玩！", target_slot),
                { { text = "太好了", cb = function() TheFrontEnd:PopScreen() end } }
            ))
        end
    end)
end

function MorgueRestoreDialog:ConfirmAndExecuteRestore(launch_immediately)
    if self.busy then
        return
    end
    local target_slot = self.selected_slot
    local existing_mode = SaveGameIndex:GetCurrentMode(target_slot)
    if existing_mode ~= nil then
        local s_char = GetCharacterDisplayName(SaveGameIndex:GetSlotCharacter(target_slot))
        local s_day = SaveGameIndex:GetSlotDay(target_slot) or 1
        TheFrontEnd:PushScreen(PopupDialogScreen(
            "确认覆盖已有存档？",
            string.format("槽位 %d 当前存有【%s · 第 %d 天】的进度。\n继续恢复将永久覆盖该槽位，是否确认？", target_slot, s_char, s_day),
            {
                {
                    text = "确认覆盖",
                    cb = function()
                        TheFrontEnd:PopScreen()
                        self:DoRestoreNow(launch_immediately)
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
    else
        self:DoRestoreNow(launch_immediately)
    end
end

function MorgueRestoreDialog:OnControl(control, down)
    if MorgueRestoreDialog._base.OnControl(self, control, down) then
        return true
    end
    if not down and control == CONTROL_CANCEL and not self.busy then
        TheFrontEnd:PopScreen(self)
        return true
    end
    return false
end

return MorgueRestoreDialog

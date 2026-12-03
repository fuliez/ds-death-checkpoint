-- ============================================================================
-- DeathChoiceScreen: 角色死亡时的抉择模态窗口
-- 支持：回到最近存档点 / 回到前一次存档点（防死档）/ 使用祭坛或复活物复活 / 接受死亡
-- 安全保护：显式屏蔽 ESC (CONTROL_CANCEL) 自动触发按钮，杜绝惊慌按 ESC 导致误删档
-- ============================================================================

local Screen = require "widgets/screen"
local Widget = require "widgets/widget"
local Image = require "widgets/image"
local Text = require "widgets/text"
local DCStyledButton = require "widgets/dc_styled_button"

local PANEL_W = 500
local BTN_W = 444
local BTN_H = 56
local BTN_GAP = 10

local function ResolvePortraitAtlasAndTex(character)
    local char = type(character) == "string" and string.lower(character) or "wilson"
    if char == "maxwell" then
        char = "waxwell"
    end
    local mod_chars = rawget(_G, "MODCHARACTERLIST")
    local is_mod_char = type(mod_chars) == "table" and table.contains(mod_chars, char)
    local atlas = is_mod_char and ("images/saveslot_portraits/" .. char .. ".xml") or "images/saveslot_portraits.xml"
    local active_list = GetActiveCharacterList and GetActiveCharacterList() or nil
    if type(active_list) == "table" and not table.contains(active_list, char) and not is_mod_char then
        char = "random"
        atlas = "images/saveslot_portraits.xml"
    end
    return atlas, char .. ".tex"
end

local DeathChoiceScreen = Class(Screen, function(self, opts)
    Screen._ctor(self, "DeathChoiceScreen")

    self.opts = opts or {}
    self.locked = false

    TheInputProxy:SetCursorVisible(true)

    -- 全屏半透明暗色遮罩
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

    local cp_info = self.opts.checkpoint_info or {}
    local res_state = self.opts.res_state or {}
    local show_prev_btn = (cp_info.has_prev == true and cp_info.prev ~= nil)
    local show_res_btn = res_state.can_resurrect or (self.opts.inactive_altar_btn ~= "hide")

    local btn_specs = {}

    -- 1. 回到最近存档点
    local latest_day = (cp_info.latest and cp_info.latest.day) or self.opts.cur_day or 1
    local latest_world = (cp_info.latest and cp_info.latest.mode_label) or self.opts.mode_cn
    local latest_tag = latest_world
        and (tostring(latest_world) .. " · 第 " .. tostring(latest_day) .. " 天")
        or ("第 " .. tostring(latest_day) .. " 天")
    table.insert(btn_specs, {
        id = "reload_latest",
        title = "回到最近存档点（" .. latest_tag .. "）",
        sub = "读取最近一次保存进度，不消耗复活源、不记入停尸间",
        theme = "primary",
        enabled = (cp_info.has_latest ~= false),
        cb = self.opts.on_reload_latest,
    })

    -- 2. 回到前一次存档点（防死档）
    if show_prev_btn then
        local prev_day = (cp_info.prev and cp_info.prev.day) or 1
        local prev_world = cp_info.prev and cp_info.prev.mode_label or nil
        local prev_tag = prev_world
            and (tostring(prev_world) .. " · 第 " .. tostring(prev_day) .. " 天")
            or ("第 " .. tostring(prev_day) .. " 天")
        table.insert(btn_specs, {
            id = "reload_prev",
            title = "回到前一次存档点（" .. prev_tag .. "）",
            sub = "回退至再上一次历史保存（遇到残血死档时使用）",
            theme = "secondary",
            enabled = true,
            cb = self.opts.on_reload_prev,
        })
    end

    -- 3. 使用祭坛 / 复活手段复活（按用户设定合并为单按钮，按原版默认优先级触发）
    if show_res_btn then
        if res_state.can_resurrect then
            table.insert(btn_specs, {
                id = "resurrect",
                title = res_state.label or "使用祭坛或复活物复活",
                sub = "按原版机制触发已激活的复活手段继续当前世界",
                theme = "altar",
                enabled = true,
                cb = self.opts.on_resurrect,
            })
        else
            table.insert(btn_specs, {
                id = "resurrect_disabled",
                title = "使用祭坛复活（未激活）",
                sub = "当前世界及关联世界均无已激活的祭坛、雕像或护符",
                theme = "disabled",
                enabled = false,
                cb = nil,
            })
        end
    end

    -- 4. 接受死亡（或冒险模式退回大门）
    if self.opts.is_adventure then
        table.insert(btn_specs, {
            id = "accept_death",
            title = "放弃本关冒险",
            sub = "结束本次麦斯威尔挑战，退回生存世界大门",
            theme = "danger",
            enabled = true,
            cb = self.opts.on_accept_death,
        })
    else
        local death_sub = self.opts.morgue_archive_enabled
            and "结算经验并归档至停尸间（随时可在停尸间恢复此存档）"
            or "结算本局经验并按原版规则永久删除当前存档"
        table.insert(btn_specs, {
            id = "accept_death",
            title = "接受死亡",
            sub = death_sub,
            theme = "danger",
            enabled = true,
            cb = self.opts.on_accept_death,
        })
    end

    local header_h = 114
    local footer_pad = 22
    local body_h = #btn_specs * BTN_H + math.max(0, #btn_specs - 1) * BTN_GAP
    local panel_h = header_h + body_h + footer_pad

    -- 阴影与双层古典木框
    self.shadow = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.shadow:SetSize(PANEL_W + 14, panel_h + 14)
    self.shadow:SetPosition(5, -5, 0)
    self.shadow:SetTint(0, 0, 0, 0.55)
    self.shadow:SetClickable(false)

    self.outer_border = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.outer_border:SetSize(PANEL_W + 4, panel_h + 4)
    self.outer_border:SetTint(162 / 255, 130 / 255, 84 / 255, 0.96)
    self.outer_border:SetClickable(false)

    self.bg = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.bg:SetSize(PANEL_W, panel_h)
    self.bg:SetTint(26 / 255, 20 / 255, 16 / 255, 0.97)
    self.bg:SetClickable(false)

    local top_y = panel_h * 0.5

    -- 左侧角色头像徽章
    local portrait_x = -PANEL_W * 0.5 + 56
    local portrait_y = top_y - 54
    self.portrait_bg = self.proot:AddChild(Image("images/saveslot_portraits.xml", "background.tex"))
    self.portrait_bg:SetPosition(portrait_x, portrait_y, 0)
    self.portrait_bg:SetScale(0.56, 0.56, 1)
    self.portrait_bg:SetClickable(false)

    local p_atlas, p_tex = ResolvePortraitAtlasAndTex(self.opts.character)
    self.portrait = self.proot:AddChild(Image(p_atlas, p_tex))
    self.portrait:SetPosition(portrait_x, portrait_y, 0)
    self.portrait:SetScale(0.56, 0.56, 1)
    self.portrait:SetClickable(false)

    -- 顶部标题与死因详情
    self.title = self.proot:AddChild(Text(TITLEFONT, 40))
    self.title:SetString("你已倒下 · 请选择命运")
    self.title:SetColour(246 / 255, 222 / 255, 174 / 255, 1)
    self.title:SetPosition(34, top_y - 36, 0)
    self.title:SetRegionSize(PANEL_W - 116, 46)
    self.title:SetHAlign(ANCHOR_LEFT)

    local info_line = string.format(
        "第 %d 天  ·  %s  ·  死因：%s",
        tonumber(self.opts.cur_day) or 1,
        tostring(self.opts.mode_cn or "未知世界"),
        tostring(self.opts.cause_cn or "未知原因")
    )
    self.subtitle = self.proot:AddChild(Text(UIFONT, 21))
    self.subtitle:SetString(info_line)
    self.subtitle:SetColour(198 / 255, 176 / 255, 140 / 255, 1)
    self.subtitle:SetPosition(34, top_y - 74, 0)
    self.subtitle:SetRegionSize(PANEL_W - 116, 28)
    self.subtitle:SetHAlign(ANCHOR_LEFT)

    self.divider = self.proot:AddChild(Image("images/global.xml", "square.tex"))
    self.divider:SetSize(PANEL_W - 36, 2)
    self.divider:SetPosition(0, top_y - 102, 0)
    self.divider:SetTint(146 / 255, 118 / 255, 80 / 255, 0.55)
    self.divider:SetClickable(false)

    -- 构建抉择按钮栈
    self.action_buttons = {}
    self.focusable_buttons = {}
    local start_btn_y = top_y - header_h - BTN_H * 0.5

    for i, spec in ipairs(btn_specs) do
        local by = start_btn_y - (i - 1) * (BTN_H + BTN_GAP)
        local btn = self.proot:AddChild(DCStyledButton(BTN_W, BTN_H, spec.title, spec.sub, spec.theme, function()
            if self.locked or not spec.enabled or spec.cb == nil then
                return
            end
            self.locked = true
            TheFrontEnd:PopScreen(self)
            spec.cb()
        end))
        btn:SetButtonPosition(0, by, 0)
        if not spec.enabled then
            btn:Disable()
        else
            table.insert(self.focusable_buttons, btn)
        end
        table.insert(self.action_buttons, btn)
    end

    -- 配置键盘/手柄上下导航焦点链
    local fcount = #self.focusable_buttons
    for idx, fbtn in ipairs(self.focusable_buttons) do
        if idx > 1 then
            fbtn:SetFocusChangeDir(MOVE_UP, self.focusable_buttons[idx - 1])
        end
        if idx < fcount then
            fbtn:SetFocusChangeDir(MOVE_DOWN, self.focusable_buttons[idx + 1])
        end
    end

    if fcount > 0 then
        self.default_focus = self.focusable_buttons[1]
    end
end)

function DeathChoiceScreen:OnControl(control, down)
    if DeathChoiceScreen._base.OnControl(self, control, down) then
        return true
    end
    -- 显式拦截 ESC / 取消键，绝不允许误触关闭或默认判死
    if control == CONTROL_CANCEL or control == CONTROL_PAUSE then
        return true
    end
    return false
end

function DeathChoiceScreen:GetHelpText()
    local controller_id = TheInput:GetControllerID()
    local t = {}
    table.insert(t, TheInput:GetLocalizedControl(controller_id, CONTROL_ACCEPT) .. " " .. STRINGS.UI.HELP.SELECT)
    return table.concat(t, "  ")
end

return DeathChoiceScreen

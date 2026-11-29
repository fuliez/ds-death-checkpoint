-- ============================================================================
-- DCStyledButton: 适配单机版 (API v6) 的自定义尺寸双行扁平手绘风按钮控件
-- 规避 ImageButton 在单机版无 SetFocusScale 且同名贴图悬停强制 1.2x 放大的问题
-- ============================================================================

local Button = require "widgets/button"
local Image = require "widgets/image"
local Text = require "widgets/text"

local THEMES = {
    primary = {
        border = { 196 / 255, 160 / 255, 92 / 255, 0.98 },
        border_focus = { 248 / 255, 214 / 255, 130 / 255, 1.0 },
        bg = { 54 / 255, 42 / 255, 26 / 255, 0.96 },
        bg_focus = { 78 / 255, 60 / 255, 36 / 255, 0.98 },
        text = { 246 / 255, 228 / 255, 184 / 255, 1.0 },
        text_focus = { 255 / 255, 246 / 255, 214 / 255, 1.0 },
        sub = { 196 / 255, 178 / 255, 142 / 255, 0.95 },
    },
    secondary = {
        border = { 118 / 255, 148 / 255, 126 / 255, 0.95 },
        border_focus = { 168 / 255, 212 / 255, 178 / 255, 1.0 },
        bg = { 34 / 255, 46 / 255, 38 / 255, 0.96 },
        bg_focus = { 48 / 255, 68 / 255, 54 / 255, 0.98 },
        text = { 222 / 255, 240 / 255, 226 / 255, 1.0 },
        text_focus = { 245 / 255, 255 / 255, 248 / 255, 1.0 },
        sub = { 168 / 255, 194 / 255, 174 / 255, 0.95 },
    },
    altar = {
        border = { 166 / 255, 124 / 255, 188 / 255, 0.95 },
        border_focus = { 218 / 255, 172 / 255, 242 / 255, 1.0 },
        bg = { 46 / 255, 32 / 255, 56 / 255, 0.96 },
        bg_focus = { 68 / 255, 46 / 255, 82 / 255, 0.98 },
        text = { 238 / 255, 216 / 255, 250 / 255, 1.0 },
        text_focus = { 252 / 255, 240 / 255, 255 / 255, 1.0 },
        sub = { 192 / 255, 168 / 255, 208 / 255, 0.95 },
    },
    danger = {
        border = { 164 / 255, 86 / 255, 82 / 255, 0.95 },
        border_focus = { 224 / 255, 120 / 255, 114 / 255, 1.0 },
        bg = { 52 / 255, 26 / 255, 26 / 255, 0.96 },
        bg_focus = { 76 / 255, 36 / 255, 36 / 255, 0.98 },
        text = { 244 / 255, 202 / 255, 198 / 255, 1.0 },
        text_focus = { 255 / 255, 228 / 255, 226 / 255, 1.0 },
        sub = { 196 / 255, 152 / 255, 148 / 255, 0.95 },
    },
    neutral = {
        border = { 132 / 255, 110 / 255, 80 / 255, 0.92 },
        border_focus = { 214 / 255, 182 / 255, 126 / 255, 1.0 },
        bg = { 38 / 255, 31 / 255, 24 / 255, 0.95 },
        bg_focus = { 58 / 255, 47 / 255, 36 / 255, 0.98 },
        text = { 226 / 255, 208 / 255, 174 / 255, 1.0 },
        text_focus = { 250 / 255, 238 / 255, 206 / 255, 1.0 },
        sub = { 172 / 255, 156 / 255, 128 / 255, 0.92 },
    },
    disabled = {
        border = { 86 / 255, 78 / 255, 68 / 255, 0.72 },
        border_focus = { 86 / 255, 78 / 255, 68 / 255, 0.72 },
        bg = { 30 / 255, 26 / 255, 22 / 255, 0.85 },
        bg_focus = { 30 / 255, 26 / 255, 22 / 255, 0.85 },
        text = { 128 / 255, 120 / 255, 108 / 255, 0.85 },
        text_focus = { 128 / 255, 120 / 255, 108 / 255, 0.85 },
        sub = { 106 / 255, 98 / 255, 88 / 255, 0.8 },
    },
}

local DCStyledButton = Class(Button, function(self, width, height, title_str, sub_str, theme_name, on_click)
    Button._ctor(self)

    self.btn_w = width or 240
    self.btn_h = height or 48
    self.theme_name = theme_name or "neutral"

    self.border = self:AddChild(Image("images/global.xml", "square.tex"))
    self.border:SetSize(self.btn_w + 2, self.btn_h + 2)
    self.border:SetClickable(false)
    self.border:MoveToBack()

    self.bg = self:AddChild(Image("images/global.xml", "square.tex"))
    self.bg:SetSize(self.btn_w, self.btn_h)
    self.bg:MoveToFront()

    self.text:MoveToFront()
    self.text:SetFont(UIFONT)

    self.subtext = self:AddChild(Text(UIFONT, 17))
    self.subtext:SetClickable(false)
    self.subtext:SetHAlign(ANCHOR_MIDDLE)
    self.subtext:SetVAlign(ANCHOR_MIDDLE)

    self:SetContent(title_str or "", sub_str)
    self:SetTheme(self.theme_name)

    if on_click ~= nil then
        self:SetOnClick(on_click)
    end
end)

function DCStyledButton:SetButtonPosition(x, y, z)
    self.o_pos = nil
    self:SetPosition(x, y, z or 0)
end

function DCStyledButton:SetContent(title_str, sub_str, title_size, sub_size)
    local has_sub = type(sub_str) == "string" and sub_str ~= ""
    local t_size = title_size or (has_sub and 23 or 22)
    local s_size = sub_size or 16

    self:SetTextSize(t_size)
    self.text:SetRegionSize(self.btn_w - 16, has_sub and 28 or (self.btn_h - 4))
    self.text:SetHAlign(ANCHOR_MIDDLE)
    self:SetText(title_str or "")

    if has_sub then
        self.text:SetPosition(0, math.floor(self.btn_h * 0.19), 0)
        self.subtext:SetSize(s_size)
        self.subtext:SetRegionSize(self.btn_w - 16, 22)
        self.subtext:SetString(sub_str)
        self.subtext:SetPosition(0, -math.floor(self.btn_h * 0.23), 0)
        self.subtext:Show()
    else
        self.text:SetPosition(0, 0, 0)
        self.subtext:SetString("")
        self.subtext:Hide()
    end
end

function DCStyledButton:ApplyVisualState()
    local pal = (not self:IsEnabled()) and THEMES.disabled or (THEMES[self.theme_name] or THEMES.neutral)
    local focused = self.focus and self:IsEnabled()

    local bcol = focused and pal.border_focus or pal.border
    local bgcol = focused and pal.bg_focus or pal.bg
    local tcol = focused and pal.text_focus or pal.text

    self.border:SetTint(bcol[1], bcol[2], bcol[3], bcol[4])
    self.bg:SetTint(bgcol[1], bgcol[2], bgcol[3], bgcol[4])
    self:SetTextColour(pal.text[1], pal.text[2], pal.text[3], pal.text[4])
    self:SetTextFocusColour(pal.text_focus[1], pal.text_focus[2], pal.text_focus[3], pal.text_focus[4])
    self.text:SetColour(tcol[1], tcol[2], tcol[3], tcol[4])
    self.subtext:SetColour(pal.sub[1], pal.sub[2], pal.sub[3], pal.sub[4])
end

function DCStyledButton:SetTheme(theme_name)
    self.theme_name = theme_name or "neutral"
    self:ApplyVisualState()
end

function DCStyledButton:OnGainFocus()
    DCStyledButton._base.OnGainFocus(self)
    self:ApplyVisualState()
end

function DCStyledButton:OnLoseFocus()
    DCStyledButton._base.OnLoseFocus(self)
    self:ApplyVisualState()
end

function DCStyledButton:Enable()
    DCStyledButton._base.Enable(self)
    self.bg:SetClickable(true)
    self:ApplyVisualState()
end

function DCStyledButton:Disable()
    DCStyledButton._base.Disable(self)
    if self.o_pos then
        self:SetPosition(self.o_pos)
    end
    self.down = false
    self:ApplyVisualState()
end

return DCStyledButton

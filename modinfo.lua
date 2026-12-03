name = "死亡回档与停尸间恢复"
description = "角色死亡时弹出抉择窗口，并支持在停尸间恢复已死亡的存档：\n\n1. 死亡抉择弹窗：角色死亡时冻结时间并弹出窗口，可自由选择「回到最近存档点」「回到前一次存档点（防死档）」「使用祭坛/复活物复活（按原版优先级自动识别试金石/肉块雕像/生命护符/魔力花/救生衣）」或「接受死亡」。\n2. 轻量防死档双备份：每次自动或手动保存前，自动轮转保留上一份历史存档点，彻底杜绝残血保存后“读档即死”的死档循环；选择回档不会污染停尸间记录。\n3. 停尸间存档恢复：选择「接受死亡」时，在原版删档前完整归档该槽位的所有跨世界存档（地表/洞穴/远古/海难/火山/哈姆雷特）与复活点状态，随时可在主菜单「停尸间」一键恢复至死亡前的存档点。\n\n注：启用本 Mod 前已存在于停尸间的旧记录因原版早已物理擦除存档文件，仅显示无备份提示。\n兼容本体 / 巨人国 / 海难 / 哈姆雷特。"
author = "fuliez"
version = "1.1.0"
forumthread = ""

-- 饥荒单机版（含 WeGame / Steam 全 DLC）固定为 API Version 6
api_version = 6

dont_starve_compatible = true
reign_of_giants_compatible = true
shipwrecked_compatible = true
hamlet_compatible = true

icon_atlas = "modicon.xml"
icon = "modicon.tex"

configuration_options =
{
    {
        name = "rolling_prev_save",
        label = "额外保留前一次存档",
        options =
        {
            { description = "开启 (防死档推荐)", data = true },
            { description = "关闭 (仅最近存档)", data = false },
        },
        default = true,
    },
    {
        name = "popup_delay",
        label = "死亡弹窗弹出时机",
        options =
        {
            { description = "死亡瞬间立即弹出", data = 0 },
            { description = "倒地动作后 (0.8秒推荐)", data = 0.8 },
            { description = "完整倒地后 (1.5秒)", data = 1.5 },
        },
        default = 0.8,
    },
    {
        name = "inactive_altar_btn",
        label = "无复活源时按钮显示",
        options =
        {
            { description = "置灰提示 (推荐)", data = "disabled" },
            { description = "直接隐藏复活按钮", data = "hide" },
        },
        default = "disabled",
    },
    {
        name = "morgue_archive_enabled",
        label = "死亡存档归档停尸间",
        options =
        {
            { description = "开启 (可在停尸间恢复)", data = true },
            { description = "关闭 (接受死亡即删档)", data = false },
        },
        default = true,
    },
    {
        name = "max_morgue_archives",
        label = "停尸间最多保留备份",
        options =
        {
            { description = "最近 5 份", data = 5 },
            { description = "最近 10 份 (推荐)", data = 10 },
            { description = "最近 20 份", data = 20 },
            { description = "最近 40 份", data = 40 },
        },
        default = 10,
    },
}

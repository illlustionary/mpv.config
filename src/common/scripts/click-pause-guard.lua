-- click-pause-guard.lua
-- 底部 OSC 控制栏可见时，点击底栏区域不触发播放 / 暂停；其余位置保持左键单击切换播放 / 暂停。
-- 播放 / 暂停仍可通过空格键、底栏按钮自身或点击视频画面完成。
-- 配合 input.conf：
--   MBTN_LEFT script-message click-pause-toggle

local mp = require 'mp'

-- 鼠标是否位于当前可见的底部控制栏区域
local function is_on_visible_bottom_bar()
    -- 皮肤（uosc / modernz / modern_glass）写入的归一化边距，b 为底栏高度占窗口高度的比例；
    -- b > 0 表示底栏当前可见，隐藏时为 0。
    local margins = mp.get_property_native('user-data/osc/margins')
    if type(margins) ~= 'table' then
        return false
    end
    local b = tonumber(margins.b)
    if not b or b <= 0 then
        return false
    end

    local osd = mp.get_property_native('osd-dimensions')
    if type(osd) ~= 'table' then
        return false
    end
    local h = tonumber(osd.h)
    if not h or h <= 0 then
        return false
    end

    local pos = mp.get_property_native('mouse-pos')
    if type(pos) ~= 'table' or pos.hover == false then
        return false
    end
    local y = tonumber(pos.y)
    if not y then
        return false
    end

    -- osd-dimensions 的 w/h 与 mouse-pos 的 x/y 均为 OSD 坐标
    return y >= h * (1 - b) - 1
end

local function toggle_pause()
    if is_on_visible_bottom_bar() then
        return
    end
    mp.commandv('cycle', 'pause')
end

mp.register_script_message('click-pause-toggle', toggle_pause)

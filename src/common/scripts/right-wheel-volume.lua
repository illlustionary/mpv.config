-- right-wheel-volume.lua
-- 仅在鼠标位于画面右半屏时，用滚轮上下调节 mpv 自身音量（步进 ±2，带 OSD 提示）。
-- 鼠标位于左半屏或窗口外时，滚轮不响应。
-- 配合 input.conf 使用：
--   WHEEL_UP   script-message right-wheel-volume up
--   WHEEL_DOWN script-message right-wheel-volume down

local mp = require 'mp'

local RIGHT_HALF_RATIO = 0.5 -- 右侧区域起始比例：0.5 表示右半屏
local STEP = 2               -- 每次滚动调节的音量步进

local function in_right_half()
    local osd = mp.get_property_native('osd-dimensions')
    if not osd or not osd.w or not osd.h or osd.w <= 0 or osd.h <= 0 then
        return false
    end

    local pos = mp.get_property_native('mouse-pos')
    if not pos or pos.hover == false then
        return false
    end

    local x = tonumber(pos.x)
    local y = tonumber(pos.y)
    if not x or not y then
        return false
    end
    if x < 0 or y < 0 or x > osd.w or y > osd.h then
        return false
    end

    return x >= osd.w * RIGHT_HALF_RATIO
end

local function on_wheel(direction)
    if not in_right_half() then
        return
    end
    local delta = direction == 'down' and -STEP or STEP
    mp.command('osd-msg add volume ' .. delta)
end

mp.register_script_message('right-wheel-volume', function(direction)
    if direction == 'up' or direction == 'down' then
        on_wheel(direction)
    end
end)

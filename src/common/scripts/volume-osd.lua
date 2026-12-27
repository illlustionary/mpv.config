-- volume-osd.lua
-- 自绘半透明音量 / 亮度 HUD（全部用 ASS 矢量图标，不依赖图标字体）：
--   · 音量 HUD：画面右侧垂直居中靠边，喇叭图标 + 竖向音量条 + 百分比（监听 volume / mute 属性）
--   · 亮度 HUD：画面左侧垂直居中靠边（与音量镜像），太阳图标 + 竖向亮度条 + 百分比
--   · 不支持亮度调节时在屏幕中央短暂显示提示
-- 亮度 HUD 由 right-wheel-volume.lua 通过 script-message 触发：
--   level-osd-brightness <0-100>
--   level-osd-brightness-unsupported

local mp = require 'mp'

local HOLD_SECONDS = 1.2      -- 音量 / 亮度 HUD 无新变化后的自动消失时间
local MESSAGE_SECONDS = 1.5   -- “不支持亮度调节”提示停留时间
local STARTUP_SUPPRESS = 1.0  -- 脚本加载后的属性变化静默时长（避免启动时音量恢复闪现 HUD）
local LOAD_SUPPRESS = 1.0     -- 每次 file-loaded 后的属性变化静默时长
local OVERLAY_Z = 2100        -- 高于 uosc(2000) / modernz(1000) 皮肤层，低于菜单层(1000000)

local osd = mp.create_osd_overlay('ass-events')
osd.z = OVERLAY_Z

local UNSUPPORTED_TEXT = '当前显示器不支持亮度调节'
local UNSUPPORTED_CHARS = 12  -- UNSUPPORTED_TEXT 的字符数（用于估算居中底板宽度）

----------------------------------------------------------------------
-- 状态
----------------------------------------------------------------------

local volume = mp.get_property_number('volume', 70) or 70
local muted = mp.get_property_bool('mute', false) and true or false

local volume_visible = false
local volume_timer = nil

local brightness_level = 0
local brightness_visible = false
local brightness_timer = nil

local message_visible = false
local message_timer = nil

local suppress_until = mp.get_time() + STARTUP_SUPPRESS

local last_data = nil
local last_w = nil
local last_h = nil

----------------------------------------------------------------------
-- 基础工具
----------------------------------------------------------------------

local function round(v)
    if v >= 0 then
        return math.floor(v + 0.5)
    end
    return -math.floor(-v + 0.5)
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- mpv 的 ass-events overlay 会把 data 的每一行直接作为 ASS 事件的 Text 字段
-- （覆盖标签 + 文本）注入 track，因此这里不能写 "Dialogue: ..." 前缀，
-- 否则前缀会被 libass 当作普通文字渲染出来。
local function event(text)
    return text
end

-- 以 \an7 定位在 (0,0)，直接使用 OSD 像素坐标绘制矢量形状
local function shape_event(path, color, alpha)
    return event(string.format(
        '{\\an7\\pos(0,0)\\p1\\1c&H%s&\\1a&H%02X&\\bord0\\shad0}%s{\\p0}',
        color, alpha, path))
end

----------------------------------------------------------------------
-- 矢量路径（先以 24x24 网格设计图标，再换算到像素坐标）
----------------------------------------------------------------------

local function poly_path(pts)
    local out = {}
    for i, p in ipairs(pts) do
        out[#out + 1] = string.format('%s %.2f %.2f', i == 1 and 'm' or 'l', p[1], p[2])
    end
    return table.concat(out, ' ')
end

-- 圆角矩形路径
local function round_rect_path(x, y, w, h, r)
    if w <= 0 or h <= 0 then
        return ''
    end
    r = math.min(r, w / 2, h / 2)
    if r < 0 then r = 0 end
    local c = 0.5522847498 * r
    return string.format(
        'm %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f ' ..
        'b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f ' ..
        'b %.2f %.2f %.2f %.2f %.2f %.2f l %.2f %.2f ' ..
        'b %.2f %.2f %.2f %.2f %.2f %.2f',
        x + r, y,
        x + w - r, y,
        x + w - r + c, y, x + w, y + r - c, x + w, y + r,
        x + w, y + h - r,
        x + w, y + h - r + c, x + w - r + c, y + h, x + w - r, y + h,
        x + r, y + h,
        x + r - c, y + h, x, y + h - r + c, x, y + h - r,
        x, y + r,
        x, y + r - c, x + r - c, y, x + r, y)
end

-- 24x24 网格内的线段（用细长四边形表示带粗细的线），返回像素坐标路径
local function line_quad(ox, oy, size, x1, y1, x2, y2, thickness)
    local s = size / 24
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len <= 0 then
        return ''
    end
    local nx, ny = -dy / len * thickness / 2, dx / len * thickness / 2
    local pts = {
        { x1 + nx, y1 + ny },
        { x2 + nx, y2 + ny },
        { x2 - nx, y2 - ny },
        { x1 - nx, y1 - ny },
    }
    local px = {}
    for i, p in ipairs(pts) do
        px[i] = { ox + p[1] * s, oy + p[2] * s }
    end
    return poly_path(px)
end

-- 24x24 网格内的圆弧带（外弧正向 + 内弧反向，闭合成月牙形），角度为度，屏幕坐标系 y 向下
local function arc_band(ox, oy, size, cx, cy, r_in, r_out, deg0, deg1, steps)
    local s = size / 24
    local a0, a1 = math.rad(deg0), math.rad(deg1)
    local pts = {}
    for i = 0, steps do
        local a = a0 + (a1 - a0) * i / steps
        pts[#pts + 1] = {
            ox + (cx + math.cos(a) * r_out) * s,
            oy + (cy + math.sin(a) * r_out) * s,
        }
    end
    for i = steps, 0, -1 do
        local a = a0 + (a1 - a0) * i / steps
        pts[#pts + 1] = {
            ox + (cx + math.cos(a) * r_in) * s,
            oy + (cy + math.sin(a) * r_in) * s,
        }
    end
    return poly_path(pts)
end

-- 喇叭图标（mute_icon=true 时为喇叭 + X，否则为喇叭 + 两道声波），返回路径列表
local function speaker_paths(ox, oy, size, mute_icon)
    local s = size / 24
    local body = {
        { 3, 9 }, { 7, 9 }, { 12, 4 }, { 12, 20 }, { 7, 15 }, { 3, 15 },
    }
    local body_px = {}
    for i, p in ipairs(body) do
        body_px[i] = { ox + p[1] * s, oy + p[2] * s }
    end
    local paths = { poly_path(body_px) }
    if mute_icon then
        paths[#paths + 1] = line_quad(ox, oy, size, 14.5, 7.5, 21.5, 14.5, 2.4)
        paths[#paths + 1] = line_quad(ox, oy, size, 21.5, 7.5, 14.5, 14.5, 2.4)
    else
        paths[#paths + 1] = arc_band(ox, oy, size, 11.0, 12.0, 3.0, 4.3, -50, 50, 10)
        paths[#paths + 1] = arc_band(ox, oy, size, 11.0, 12.0, 6.4, 7.7, -50, 50, 12)
    end
    return table.concat(paths, ' ')
end

-- 太阳图标：中心圆盘 + 8 条放射光线
local function sun_paths(ox, oy, size)
    local s = size / 24
    local cx, cy, r = 12, 12, 4.6
    local steps = 24
    local disc = {}
    for i = 0, steps - 1 do
        local a = (i / steps) * math.pi * 2
        disc[#disc + 1] = {
            ox + (cx + math.cos(a) * r) * s,
            oy + (cy + math.sin(a) * r) * s,
        }
    end
    local paths = { poly_path(disc) }
    for i = 0, 7 do
        local a = math.rad(i * 45)
        local x1, y1 = 12 + math.cos(a) * 7.4, 12 + math.sin(a) * 7.4
        local x2, y2 = 12 + math.cos(a) * 10.2, 12 + math.sin(a) * 10.2
        paths[#paths + 1] = line_quad(ox, oy, size, x1, y1, x2, y2, 2.2)
    end
    return table.concat(paths, ' ')
end

----------------------------------------------------------------------
-- HUD 绘制
----------------------------------------------------------------------

-- 绘制一侧的胶囊 HUD：半透明深色胶囊 + 图标 + 竖向条 + 百分比
-- side: 'right' | 'left'；icon_kind: 'speaker' | 'mute' | 'sun'
local function draw_hud(w, h, k, side, icon_kind, ratio, text)
    local cw = round(54 * k)
    local ch = round(236 * k)
    local margin = round(22 * k)
    local x0
    if side == 'right' then
        x0 = w - margin - cw
    else
        x0 = margin
    end
    local y0 = round((h - ch) / 2)
    local cx = x0 + cw / 2

    local parts = {}

    -- 1. 半透明深色胶囊底板
    parts[#parts + 1] = shape_event(round_rect_path(x0, y0, cw, ch, 18 * k), '000000', 0x66)

    -- 2. 图标（白色矢量）
    local icon_size = 26 * k
    local icon_x = cx - icon_size / 2
    local icon_y = y0 + 20 * k
    local icon_path
    if icon_kind == 'sun' then
        icon_path = sun_paths(icon_x, icon_y, icon_size)
    else
        icon_path = speaker_paths(icon_x, icon_y, icon_size, icon_kind == 'mute')
    end
    parts[#parts + 1] = shape_event(icon_path, 'FFFFFF', 0x00)

    -- 3. 竖向条轨道
    local bar_w = math.max(4, round(10 * k))
    local bar_x = cx - bar_w / 2
    local bar_top = y0 + 60 * k
    local bar_h = 112 * k
    local bar_bottom = bar_top + bar_h
    local bar_r = bar_w / 2
    parts[#parts + 1] = shape_event(round_rect_path(bar_x, bar_top, bar_w, bar_h, bar_r), 'FFFFFF', 0x66)

    -- 4. 竖向条填充（从底部向上）
    if ratio and ratio > 0 then
        local fill_h = bar_h * clamp(ratio, 0, 1)
        if fill_h > 0.01 then
            parts[#parts + 1] = shape_event(
                round_rect_path(bar_x, bar_bottom - fill_h, bar_w, fill_h, math.min(bar_r, fill_h / 2)),
                'FFFFFF', 0x10)
        end
    end

    -- 5. 百分比数字（默认样式，白色，无边框阴影；16px 可保证 “200%” 不超出 54 宽胶囊）
    local fs = math.max(8, round(16 * k))
    parts[#parts + 1] = event(string.format(
        '{\\rDefault\\an5\\pos(%.2f,%.2f)\\fs%d\\c&HFFFFFF&\\bord0\\shad0}%s',
        cx, y0 + 206 * k, fs, text))

    return table.concat(parts, '\n')
end

-- 居中提示（不支持亮度调节）
local function draw_message(w, h, k)
    local fs = math.max(10, round(20 * k))
    local box_w = UNSUPPORTED_CHARS * fs + 36 * k
    local box_h = fs + 28 * k
    local x = (w - box_w) / 2
    local y = (h - box_h) / 2
    local parts = {
        shape_event(round_rect_path(x, y, box_w, box_h, 14 * k), '000000', 0x66),
        event(string.format(
            '{\\rDefault\\an5\\pos(%.2f,%.2f)\\fs%d\\c&HFFFFFF&\\bord0\\shad0}%s',
            w / 2, h / 2, fs, UNSUPPORTED_TEXT)),
    }
    return table.concat(parts, '\n')
end

----------------------------------------------------------------------
-- 渲染
----------------------------------------------------------------------

local function render()
    if not (volume_visible or brightness_visible or message_visible) then
        if last_data ~= nil then
            osd:remove()
            last_data, last_w, last_h = nil, nil, nil
        end
        return
    end

    local dim = mp.get_property_native('osd-dimensions')
    if not dim or not dim.w or not dim.h or dim.w <= 0 or dim.h <= 0 then
        return
    end
    local w, h = math.floor(dim.w + 0.5), math.floor(dim.h + 0.5)
    if w <= 0 or h <= 0 then
        return
    end
    local k = h / 720

    local chunks = {}

    if volume_visible then
        local level = muted and 0 or volume
        if level < 0 then level = 0 end
        -- 音量条以 mpv 的 volume-max（本配置为 200）为满格，而不是写死 100
        local volume_max = mp.get_property_number('volume-max', 100) or 100
        if volume_max <= 0 then volume_max = 100 end
        chunks[#chunks + 1] = draw_hud(
            w, h, k, 'right',
            muted and 'mute' or 'speaker',
            clamp(level / volume_max, 0, 1),
            string.format('%d%%', round(level)))
    end

    if brightness_visible then
        local level = clamp(brightness_level, 0, 100)
        chunks[#chunks + 1] = draw_hud(
            w, h, k, 'left',
            'sun',
            level / 100,
            string.format('%d%%', round(level)))
    end

    if message_visible then
        chunks[#chunks + 1] = draw_message(w, h, k)
    end

    local data = table.concat(chunks, '\n')
    if last_data == data and last_w == w and last_h == h then
        return
    end

    osd.res_x = w
    osd.res_y = h
    osd.data = data
    osd.z = OVERLAY_Z
    osd:update()
    last_data, last_w, last_h = data, w, h
end

----------------------------------------------------------------------
-- 显示 / 自动隐藏
----------------------------------------------------------------------

local function show_volume()
    volume_visible = true
    if volume_timer then
        volume_timer:kill()
    end
    volume_timer = mp.add_timeout(HOLD_SECONDS, function()
        volume_timer = nil
        volume_visible = false
        render()
    end)
    render()
end

local function show_brightness(level)
    brightness_level = level
    brightness_visible = true
    if brightness_timer then
        brightness_timer:kill()
    end
    brightness_timer = mp.add_timeout(HOLD_SECONDS, function()
        brightness_timer = nil
        brightness_visible = false
        render()
    end)
    render()
end

local function show_unsupported()
    message_visible = true
    if message_timer then
        message_timer:kill()
    end
    message_timer = mp.add_timeout(MESSAGE_SECONDS, function()
        message_timer = nil
        message_visible = false
        render()
    end)
    render()
end

local function in_suppress_window()
    return mp.get_time() < suppress_until
end

----------------------------------------------------------------------
-- 音量 / 静音属性监听
----------------------------------------------------------------------

local volume_ready = false
mp.observe_property('volume', 'number', function(_, value)
    local v = tonumber(value)
    if not v then return end
    if not volume_ready then
        -- 忽略注册时的初始回调
        volume_ready = true
        volume = v
        return
    end
    if v == volume then return end
    volume = v
    if in_suppress_window() then return end
    show_volume()
end)

local mute_ready = false
mp.observe_property('mute', 'bool', function(_, value)
    local m = value and true or false
    if not mute_ready then
        mute_ready = true
        muted = m
        return
    end
    if m == muted then return end
    muted = m
    if in_suppress_window() then return end
    show_volume()
end)

-- 切文件后短时间内忽略音量属性变化（恢复 watch_later 音量等）
mp.register_event('file-loaded', function()
    suppress_until = mp.get_time() + LOAD_SUPPRESS
end)

----------------------------------------------------------------------
-- 亮度 script-message
----------------------------------------------------------------------

mp.register_script_message('level-osd-brightness', function(value)
    local level = tonumber(value)
    if not level then return end
    show_brightness(clamp(level, 0, 100))
end)

mp.register_script_message('level-osd-brightness-unsupported', function()
    show_unsupported()
end)

----------------------------------------------------------------------
-- 窗口尺寸变化时按新尺寸重绘
----------------------------------------------------------------------

mp.observe_property('osd-dimensions', 'native', function()
    if volume_visible or brightness_visible or message_visible then
        render()
    end
end)

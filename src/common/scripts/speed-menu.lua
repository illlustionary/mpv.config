-- scripts/speed-menu.lua
-- 倍速菜单：ModernZ / modern_glass 的倍速按钮点击，以及 uosc 倍速控件单击。
-- 滚轮调速、uosc 拖拽调速与右键重置仍由各皮肤原有逻辑处理。
local utils = require('mp.utils')
local msg = require('mp.msg')

local SPEED_PRESETS = { 0.5, 0.75, 1, 1.25, 1.5, 2, 3 }

local function get_current_speed()
    return mp.get_property_number('speed', 1) or 1
end

local function is_current_speed(current, preset)
    return math.abs(current - preset) < 0.001
end

local function format_label(preset)
    return string.format('%g×', preset)
end

local function format_command(preset)
    return string.format('set speed %g', preset)
end

-- ModernZ / modern_glass：通过项目自带的 menu 插件显示菜单
local function open_for_modernz()
    local current = get_current_speed()
    local items = {}
    for _, preset in ipairs(SPEED_PRESETS) do
        items[#items + 1] = {
            title = format_label(preset),
            cmd = format_command(preset),
            state = is_current_speed(current, preset) and { 'checked' } or {},
        }
    end
    mp.commandv('script-message-to', 'menu', 'show-items', utils.format_json(items))
end

-- uosc：使用 uosc 的 open-menu 菜单
local function open_for_uosc()
    local current = get_current_speed()
    local items = {}
    for _, preset in ipairs(SPEED_PRESETS) do
        items[#items + 1] = {
            title = format_label(preset),
            value = format_command(preset),
            active = is_current_speed(current, preset),
        }
    end
    local menu = {
        type = 'speed',
        items = items,
    }
    local json = utils.format_json(menu)
    if not json then
        msg.error('speed-menu: failed to encode menu data')
        return
    end
    mp.commandv('script-message-to', 'uosc', 'open-menu', json)
end

mp.register_script_message('speed-menu-open', open_for_modernz)
mp.register_script_message('speed-menu-open-uosc', open_for_uosc)

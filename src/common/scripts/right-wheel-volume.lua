-- right-wheel-volume.lua
-- 左右半屏滚轮控制（文件名保留，避免遗漏既有引用；脚本消息名：wheel-control）
--   · 鼠标在画面右半屏：滚轮上下调节 mpv 音量（步进 ±2，no-osd；HUD 由 volume-osd.lua 监听属性显示）
--   · 鼠标在画面左半屏（仅 Windows）：滚轮上下调节系统 / 显示器亮度（步进 ±5）
--       通过常驻 PowerShell 子进程 scripts/brightness-helper.ps1 调节：
--       优先 DDC/CI，读取或写入失败时回退 WMI 一次，均不支持时提示“当前显示器不支持亮度调节”
--   · 鼠标不在窗口内或越界：不响应
-- 配合 input.conf：
--   WHEEL_UP   script-message wheel-control up
--   WHEEL_DOWN script-message wheel-control down

local mp = require 'mp'

local VOLUME_STEP = 2
local BRIGHTNESS_STEP = 5
local HALF_RATIO = 0.5

local HELPER_SCRIPT = 'scripts/brightness-helper.ps1'
local POLL_INTERVAL = 0.03        -- 轮询响应文件间隔（秒）
local FIRST_REQUEST_TIMEOUT = 10.0 -- 首次请求含 helper 启动、Add-Type 编译与通道探测（本机实测约 5 秒）
local REQUEST_TIMEOUT = 2.5       -- 后续单次请求超时

----------------------------------------------------------------------
-- 鼠标区域判定
----------------------------------------------------------------------

-- 返回 'left' | 'right' | nil（不在窗口内或越界）
local function get_zone()
    local osd = mp.get_property_native('osd-dimensions')
    if not osd or not osd.w or not osd.h or osd.w <= 0 or osd.h <= 0 then
        return nil
    end

    local pos = mp.get_property_native('mouse-pos')
    if not pos or pos.hover == false then
        return nil
    end

    local x = tonumber(pos.x)
    local y = tonumber(pos.y)
    if not x or not y then
        return nil
    end
    if x < 0 or y < 0 or x > osd.w or y > osd.h then
        return nil
    end

    if x < osd.w * HALF_RATIO then
        return 'left'
    end
    return 'right'
end

local function is_windows()
    local p = mp.get_property('platform') or ''
    return p == 'win32' or p == 'windows'
end

local function round(v)
    if v >= 0 then
        return math.floor(v + 0.5)
    end
    return -math.floor(-v + 0.5)
end

local function file_exists(path)
    local f = io.open(path, 'rb')
    if f then
        f:close()
        return true
    end
    return false
end

local function join_path(dir, name)
    local sep = package.config:sub(1, 1)
    -- mp.get_script_directory() 可能返回含 "/" 的路径，统一成当前平台的分隔符
    local d = dir:gsub('[/\\]', sep)
    while #d > 1 and d:sub(-1) == sep do
        d = d:sub(1, -2)
    end
    return d .. sep .. name
end

-- 优先使用脚本同目录下的 brightness-helper.ps1（mp.get_script_directory），
-- 取不到（函数不存在 / 返回空 / 文件不在同目录）时再回退配置目录查找
local function find_helper_path()
    if type(mp.get_script_directory) == 'function' then
        local ok, dir = pcall(mp.get_script_directory)
        if ok and type(dir) == 'string' and dir ~= '' then
            local path = join_path(dir, 'brightness-helper.ps1')
            if file_exists(path) then
                return path
            end
        end
    end
    return mp.find_config_file(HELPER_SCRIPT)
end

----------------------------------------------------------------------
-- 亮度辅助进程管理（常驻 PowerShell 子进程 + 临时文件 IPC）
----------------------------------------------------------------------

local B = {
    cmd_file = nil,
    resp_file = nil,
    parent_pid = 0,
    proc = nil,            -- command_native_async 返回的句柄（用于 abort）
    token = nil,           -- 当前 helper 的标识，忽略旧进程的退出回调
    started = false,
    inflight = nil,        -- { id = number } 当前等待响应的请求
    pending = 0,           -- 尚未发送的累计亮度增量
    next_id = 0,
    has_response = false,   -- 当前 helper 是否已成功响应过（用于首次请求放宽超时）
    poll_timer = nil,
    timeout_timer = nil,
    shutting_down = false,
}

local pump -- 前向声明

local function send_brightness(level)
    mp.commandv('script-message', 'level-osd-brightness', tostring(level))
end

local function send_unsupported()
    mp.commandv('script-message', 'level-osd-brightness-unsupported')
end

local function cleanup_files()
    if B.cmd_file then
        os.remove(B.cmd_file)
    end
    if B.resp_file then
        os.remove(B.resp_file)
        os.remove(B.resp_file .. '.tmp')
    end
end

local function stop_request_timers()
    if B.poll_timer then
        B.poll_timer:kill()
        B.poll_timer = nil
    end
    if B.timeout_timer then
        B.timeout_timer:kill()
        B.timeout_timer = nil
    end
end

local function init_paths()
    if B.cmd_file then
        return true
    end
    local temp = os.getenv('TEMP') or os.getenv('TMP')
    if not temp or temp == '' then
        return false
    end
    local pid = math.floor(tonumber(mp.get_property_number('pid')) or 0)
    if pid < 0 then pid = 0 end
    local sep = package.config:sub(1, 1)
    local base = temp .. sep .. string.format('mpv-brightness-%d', pid)
    B.cmd_file = base .. '-cmd.txt'
    B.resp_file = base .. '-resp.txt'
    B.parent_pid = pid
    return true
end

local function find_powershell()
    local root = os.getenv('SystemRoot') or os.getenv('WINDIR')
    if root and root ~= '' then
        local path = root .. '\\System32\\WindowsPowerShell\\v1.0\\powershell.exe'
        if file_exists(path) then
            return path
        end
    end
    return 'powershell.exe'
end

local function write_cmd(text)
    if not B.cmd_file then
        return false
    end
    local f = io.open(B.cmd_file, 'w')
    if not f then
        return false
    end
    local ok = f:write(text)
    f:close()
    return ok ~= nil
end

local function read_resp()
    if not B.resp_file then
        return nil
    end
    local f = io.open(B.resp_file, 'r')
    if not f then
        return nil
    end
    local content = f:read('*a')
    f:close()
    if not content then
        return nil
    end
    return content:match('^%s*(%d+)%s+(%S+)%s*(.-)%s*$')
end

local function abort_helper()
    local proc = B.proc
    B.proc = nil
    B.started = false
    B.token = nil
    if proc then
        pcall(mp.abort_async_command, proc)
    end
end

local function finish_request(status, rest)
    stop_request_timers()
    B.inflight = nil
    B.has_response = true
    if status == 'ok' then
        local level = tonumber(rest and rest:match('^(%-?%d+)') or '')
        if level then
            send_brightness(round(level))
        else
            send_unsupported()
        end
    else
        -- unsupported / error 均提示当前显示器不支持亮度调节
        send_unsupported()
    end
    pump()
end

local function poll_response()
    B.poll_timer = nil
    local inflight = B.inflight
    if not inflight then
        return
    end
    local id, status, rest = read_resp()
    if id and tonumber(id) == inflight.id then
        finish_request(status, rest)
        return
    end
    B.poll_timer = mp.add_timeout(POLL_INTERVAL, poll_response)
end

local function on_request_timeout()
    B.timeout_timer = nil
    if not B.inflight then
        return
    end
    B.inflight = nil
    if B.poll_timer then
        B.poll_timer:kill()
        B.poll_timer = nil
    end
    mp.msg.warn('brightness request timed out')
    if B.pending ~= 0 then
        pump()
    end
end

local function start_helper()
    if B.started then
        return true
    end
    if not init_paths() then
        mp.msg.warn('TEMP directory unavailable for brightness helper')
        return false
    end
    local helper_path = find_helper_path()
    if not helper_path then
        mp.msg.warn('brightness-helper.ps1 not found')
        return false
    end

    cleanup_files()
    -- 预先创建空命令文件：helper 以命令文件长时间缺失作为退出条件之一
    local f = io.open(B.cmd_file, 'w')
    if not f then
        mp.msg.warn('cannot create brightness command file')
        return false
    end
    f:close()

    local token = {}
    B.token = token
    local function on_helper_exit()
        if B.token ~= token then
            return
        end
        B.token = nil
        B.proc = nil
        B.started = false
        if B.shutting_down then
            return
        end
        local had_inflight = B.inflight ~= nil
        if had_inflight then
            stop_request_timers()
            B.inflight = nil
        end
        B.pending = 0
        B.has_response = false
        cleanup_files()
        if had_inflight then
            send_unsupported()
        end
    end

    local args = {
        find_powershell(),
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-WindowStyle', 'Hidden',
        '-File', helper_path,
        '-CmdFile', B.cmd_file,
        '-RespFile', B.resp_file,
        '-ParentPid', tostring(B.parent_pid),
    }

    local ok, handle, err = pcall(mp.command_native_async, {
        name = 'subprocess',
        args = args,
        playback_only = false,
    }, on_helper_exit)
    if not ok or not handle then
        B.token = nil
        cleanup_files()
        mp.msg.warn('failed to start brightness helper: ' .. tostring(err))
        return false
    end

    B.proc = handle
    B.started = true
    return true
end

pump = function()
    if B.shutting_down or B.inflight then
        return
    end
    if B.pending == 0 then
        return
    end
    if not B.started then
        if not start_helper() then
            B.pending = 0
            send_unsupported()
            return
        end
    end

    local delta = B.pending
    B.pending = 0
    B.next_id = B.next_id + 1
    local id = B.next_id
    if not write_cmd(string.format('%d %d', id, delta)) then
        abort_helper()
        cleanup_files()
        send_unsupported()
        return
    end

    B.inflight = { id = id }
    local timeout = B.has_response and REQUEST_TIMEOUT or FIRST_REQUEST_TIMEOUT
    if B.timeout_timer then
        B.timeout_timer:kill()
    end
    B.timeout_timer = mp.add_timeout(timeout, on_request_timeout)
    if B.poll_timer then
        B.poll_timer:kill()
    end
    B.poll_timer = mp.add_timeout(POLL_INTERVAL, poll_response)
end

local function adjust_brightness(delta)
    if not init_paths() then
        send_unsupported()
        return
    end
    -- 请求进行中继续累积，等上一个请求完成后再发送累计值（合并请求，避免积压）
    B.pending = B.pending + delta
    pump()
end

----------------------------------------------------------------------
-- 滚轮消息处理
----------------------------------------------------------------------

local function on_wheel(direction)
    local zone = get_zone()
    if not zone then
        return
    end
    local sign = direction == 'down' and -1 or 1

    if zone == 'right' then
        -- 音量 HUD 由 volume-osd.lua 监听 volume / mute 属性显示
        mp.command('no-osd add volume ' .. (sign * VOLUME_STEP))
    elseif zone == 'left' then
        if is_windows() then
            adjust_brightness(sign * BRIGHTNESS_STEP)
        end
    end
end

local function handle_message(direction)
    if direction == 'up' or direction == 'down' then
        on_wheel(direction)
    end
end

mp.register_script_message('wheel-control', handle_message)
-- 兼容旧消息名（旧版 input.conf 可能仍调用 right-wheel-volume）
mp.register_script_message('right-wheel-volume', handle_message)

----------------------------------------------------------------------
-- 后台预热：Windows 下脚本加载约 1 秒后自动启动 helper（不阻塞）
-- 预热完成后首次左半屏滚轮直接写命令即可；预热失败或 helper 退出后，
-- 滚轮处理仍会走懒启动逻辑重新拉起
----------------------------------------------------------------------

mp.add_timeout(1.0, function()
    if B.shutting_down or B.started then
        return
    end
    if not is_windows() then
        return
    end
    start_helper()
end)

----------------------------------------------------------------------
-- 退出清理
----------------------------------------------------------------------

mp.register_event('shutdown', function()
    B.shutting_down = true
    B.token = nil
    stop_request_timers()
    if B.cmd_file then
        if B.started then
            -- 写入退出命令并清理临时文件；helper 即使未读到退出命令，
            -- 也会因父进程退出（或命令文件持续缺失）自行退出并清理残留
            write_cmd(string.format('%d exit', B.next_id + 1))
        end
        cleanup_files()
    end
end)

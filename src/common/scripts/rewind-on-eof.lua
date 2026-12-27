-- rewind-on-eof.lua
-- 播放到文件末尾后回到开头并暂停，而不是卸载文件 / 停在结尾。
-- 依赖 custom-opts.conf 中的 keep-open=yes（否则文件在 EOF 时会被立即卸载）。
-- keep-open=yes 只在当前文件是播放列表最后一项时生效，因此播放列表中还有下一个文件时仍会正常自动播放。

local mp = require 'mp'

local rewinding = false

local function on_eof_reached(_, value)
    if not value then
        rewinding = false
        return
    end
    if rewinding then
        return
    end
    rewinding = true
    -- keep-open 触发时已经停在结尾，先确保暂停，再精确跳回开头
    mp.set_property_bool('pause', true)
    mp.commandv('seek', '0', 'absolute+exact')
end

mp.observe_property('eof-reached', 'bool', on_eof_reached)

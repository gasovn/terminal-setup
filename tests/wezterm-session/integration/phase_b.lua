-- Phase B: rebuild the session from the snapshot phase A left behind, then
-- capture again. The dialog is bypassed on purpose -- it needs a human, and
-- what is being verified here is the rebuild, not the menu.

local wezterm = require 'wezterm'

local repo = assert(os.getenv('SESSION_REPO'), 'SESSION_REPO is not set')
local out = assert(os.getenv('SESSION_OUT'), 'SESSION_OUT is not set')
local state = assert(os.getenv('SESSION_STATE'), 'SESSION_STATE is not set')

package.path = repo .. '/configs/wezterm/?.lua;' .. package.path

local restore = require 'session.restore'
local snapshot = require 'session.snapshot'
local store_mod = require 'session.store'
local lastcmd = require 'session.lastcmd'

local function write(name, text)
    local f = assert(io.open(out .. '/' .. name, 'w'))
    f:write(text)
    f:close()
end

-- What the round trip compares is the layout. OS focus is a property of the
-- window manager, legitimately differs between two runs, and is noise here.
local function ignore_focus(model)
    for _, w in ipairs(model.windows) do
        w.is_focused = false
    end
    return model
end

local shell = { 'bash', '-c',
    'printf %s "$WEZTERM_RESTORE_CMD" > "$SESSION_OUT/env-$WEZTERM_PANE.txt"; sleep 6' }

wezterm.on('gui-startup', function()
    wezterm.GLOBAL.session = { seeds = {} }
    local seeds = lastcmd.seed_store(wezterm.GLOBAL.session.seeds,
        wezterm.json_encode, wezterm.json_parse)
    local store = store_mod.new {
        dir = state,
        encode = wezterm.json_encode,
        decode = wezterm.json_parse,
        log = function() end,
    }

    local saved = store:read()
    if not saved then
        write('b.txt', 'NO SNAPSHOT')
        wezterm.mux.spawn_window {}
        return
    end

    restore.build(wezterm.mux, saved.windows, {
        resolve_cwd = function(cwd) return cwd or wezterm.home_dir end,
        set_color = function() end,
        log = function() end,
        seed = seeds.put,
        shell = shell,
    })

    wezterm.time.call_after(2, function()
        local model = snapshot.capture(wezterm.mux, {
            colors = {}, last_active = {}, now = 1000, log = function() end,
            last_for = function(p)
                return lastcmd.for_pane(p, {
                    read_agent = function() return nil end,
                    read_seed = seeds.get,
                })
            end,
        })
        write('b.txt', snapshot.fingerprint(ignore_focus(model)))
    end)
end)

return { default_prog = shell }

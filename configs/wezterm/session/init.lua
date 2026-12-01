-- Session restore: mirrors the mux to disk and offers to rebuild it at startup.
--
-- This is the only module under session/ that touches wezterm directly; the
-- rest take their dependencies as arguments so they can be unit-tested.

local wezterm = require 'wezterm'
local act = wezterm.action
local engine_mod = require 'session.engine'
local restore = require 'session.restore'
local snapshot = require 'session.snapshot'
local store_mod = require 'session.store'
local lastcmd = require 'session.lastcmd'

local M = {}

local function log(msg)
    wezterm.log_info(msg)
end

local function shell_quote(path)
    return "'" .. path:gsub("'", "'\\''") .. "'"
end

local function dir_exists(path)
    local ok = os.execute('test -d ' .. shell_quote(path))
    return ok == true or ok == 0
end

local function state_dir()
    local base = os.getenv('XDG_STATE_HOME')
    if base == nil or base == '' then
        base = wezterm.home_dir .. '/.local/state'
    end
    return base .. '/wezterm-session'
end

-- Written by the SessionStart hook from agent-configs (wezterm-pane-agent.sh).
-- Pane ids restart with every wezterm process, so the file name carries the
-- GUI pid as well.
local function read_agent(pane_id)
    local path = string.format('%s/agents/%d-%s.json',
        state_dir(), wezterm.procinfo.pid(), tostring(pane_id))
    local f = io.open(path, 'r')
    if f == nil then return nil end
    local text = f:read('a')
    f:close()
    local ok, data = pcall(wezterm.json_parse, text)
    if ok then return data end
    return nil
end

-- Files of a wezterm that is gone point at panes that no longer exist; files of
-- another running wezterm belong to it and stay. At gui-startup this process has
-- no panes yet, so a file with its own pid is a leftover of an earlier wezterm.
local function prune_agents()
    local ok, files = pcall(wezterm.read_dir, state_dir() .. '/agents')
    if not ok then return end
    local own = tostring(wezterm.procinfo.pid())
    for _, path in ipairs(files) do
        local pid = path:match('/(%d+)%-%d+%.json$')
        if pid then
            local alive = pid ~= own and io.open('/proc/' .. pid .. '/stat', 'r')
            if alive then alive:close() else os.remove(path) end
        end
    end
end

local function make_ctx(shell)
    wezterm.GLOBAL.session = wezterm.GLOBAL.session or { last_active = {} }
    wezterm.GLOBAL.session.seeds = wezterm.GLOBAL.session.seeds or {}
    local seeds = lastcmd.seed_store(wezterm.GLOBAL.session.seeds,
        wezterm.json_encode, wezterm.json_parse)

    return {
        last_active = wezterm.GLOBAL.session.last_active,
        -- Colours are filled lazily by utils.tab_color_override when the colour
        -- picker's marker file is consumed, so read them through a proxy rather
        -- than snapshotting the table once at startup.
        colors = setmetatable({}, {
            __index = function(_, key)
                return (wezterm.GLOBAL.tab_colors or {})[key]
            end,
        }),
        now = os.time(),
        log = log,
        resolve_cwd = function(cwd)
            return restore.resolve_cwd(cwd, dir_exists, wezterm.home_dir)
        end,
        set_color = function(tab_id, color)
            wezterm.GLOBAL.tab_colors = wezterm.GLOBAL.tab_colors or {}
            wezterm.GLOBAL.tab_colors[tostring(tab_id)] = color
        end,
        last_for = function(pane)
            return lastcmd.for_pane(pane, { read_agent = read_agent, read_seed = seeds.get })
        end,
        seed = seeds.put,
        shell = shell,
    }
end

local function describe(window, index)
    local names = {}
    for _, tab in ipairs(window.tabs) do
        if tab.title then table.insert(names, tab.title) end
        if #names == 3 then break end
    end

    local when = 'time unknown'
    if window.last_active then
        when = os.date('%d.%m %H:%M', window.last_active)
    end

    return string.format('Window %d · %s · %d tabs · %s · %s',
        index, window.workspace, #window.tabs,
        #names > 0 and table.concat(names, ', ') or 'unnamed', when)
end

local function close_bootstrap(window, pane, attempts)
    local ok, windows = pcall(function() return wezterm.gui.gui_windows() end)
    local on_screen
    if ok and windows then on_screen = #windows end

    local decision = engine_mod.bootstrap_close_decision(on_screen, attempts)

    if decision == 'close' then
        pcall(function()
            window:perform_action(act.CloseCurrentTab { confirm = false }, pane)
        end)
    elseif decision == 'wait' then
        wezterm.time.call_after(0.1, function()
            close_bootstrap(window, pane, attempts - 1)
        end)
    else
        log('session: the restored windows never reached the screen, keeping the bootstrap one')
    end
end

local function selector(eng, model, on_dismiss)
    local choices = { { label = 'Restore everything', id = 'all' } }
    for index, window in ipairs(model.windows) do
        table.insert(choices, { label = describe(window, index), id = tostring(index) })
    end
    table.insert(choices, { label = 'Start clean', id = 'clean' })

    return act.InputSelector {
        title = 'Restore session',
        choices = choices,
        action = wezterm.action_callback(function(window, pane, id, _label)
            if id == nil then
                -- Escape: ask again on the next tick instead of guessing.
                on_dismiss()
                return
            end
            if id == 'clean' then
                eng:start_clean()
                return
            end

            local restored = false
            if id == 'all' then
                restored = eng:restore_windows(model.windows)
            else
                local chosen = model.windows[tonumber(id)]
                if chosen then
                    restored = eng:restore_windows({ chosen })
                else
                    eng:arm()
                end
            end

            -- A failed restore must still leave the user a terminal.
            if restored then
                close_bootstrap(window, pane, 20)
            end
        end),
    }
end

function M.setup(opts)
    local store = store_mod.new {
        dir = state_dir(),
        encode = wezterm.json_encode,
        decode = wezterm.json_parse,
        log = log,
    }

    local eng = engine_mod.new {
        mux = wezterm.mux,
        store = store,
        snapshot = snapshot,
        restore = restore,
        ctx = make_ctx(opts.shell),
        now = os.time,
        log = log,
        on_arm = function() wezterm.GLOBAL.session.armed = true end,
    }
    -- A config reload rebuilds the engine but not gui-startup, so the armed
    -- state is carried over in GLOBAL; a fresh process starts with it empty.
    if wezterm.GLOBAL.session.armed then eng:arm() end

    local pending, asking = nil, false

    wezterm.on('gui-startup', function(cmd)
        local pruned, prune_err = pcall(prune_agents)
        if not pruned then
            log('session: cannot prune agent records: ' .. tostring(prune_err))
        end
        local ok, saved = pcall(function() return eng:pending() end)
        if not ok then
            log('session: cannot read snapshot: ' .. tostring(saved))
            saved = nil
        end

        wezterm.mux.spawn_window(cmd or {})

        if saved then
            pending = saved
        else
            eng:arm()
        end
    end)

    -- statusbar.lua registers its own update-status handler; both run, verified
    -- on a real wezterm, so nothing there has to be touched.
    wezterm.on('update-status', function(window, pane)
        if pending then
            if eng.armed then
                pending = nil
            elseif not asking then
                -- A latch left set by a throwing dialog would silence tick()
                -- for the rest of the session, so it is released on failure.
                asking = true
                local ok, err = pcall(function()
                    window:perform_action(
                        selector(eng, pending, function() asking = false end), pane)
                end)
                if not ok then
                    asking = false
                    log('session: cannot show the restore dialog: ' .. tostring(err))
                end
            end
            return
        end
        eng:tick()
    end)
end

return M

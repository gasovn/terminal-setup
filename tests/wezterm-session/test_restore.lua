local h = require 'harness'
local fakes = require 'fakes'
local restore = require 'session.restore'

local function ctx(colors)
    return {
        resolve_cwd = function(cwd) return cwd end,
        set_color = function(tab_id, color) colors[tostring(tab_id)] = color end,
        log = function() end,
        seed = function() end,
        shell = { '/usr/bin/fish' },
    }
end

local function leaf(cwd, zoomed)
    return { kind = 'leaf', cwd = cwd, zoomed = zoomed or false }
end

h.it('spawns one window with one tab and activates it', function()
    local rec = fakes.recorder()

    restore.build(fakes.mux(rec, {}), { {
        workspace = 'main',
        tabs = { { is_active = true, layout = leaf('/home/wolf/code') } },
    } }, ctx({}))

    h.eq(#rec.calls, 2)
    h.eq(rec.calls[1].op, 'spawn_window')
    h.eq(rec.calls[1].workspace, 'main')
    h.eq(rec.calls[1].cwd, '/home/wolf/code')
    h.eq(rec.calls[2].op, 'activate_tab')
    h.eq(rec.calls[2].tab, rec.calls[1].tab)
end)

h.it('replays a nested split tree in depth-first order', function()
    local rec = fakes.recorder()

    restore.build(fakes.mux(rec, {}), { {
        workspace = 'main',
        tabs = { {
            is_active = true,
            layout = {
                kind = 'split', dir = 'Right', ratio = 0.25,
                a = {
                    kind = 'split', dir = 'Bottom', ratio = 0.25,
                    a = leaf('/upper'), b = leaf('/lower'),
                },
                b = leaf('/right'),
            },
        } },
    } }, ctx({}))

    local splits = {}
    for _, call in ipairs(rec.calls) do
        if call.op == 'split' then table.insert(splits, call) end
    end

    h.eq(#splits, 2)
    -- The outer split comes first and carries the cwd of its own subtree.
    h.eq(splits[1].dir, 'Right')
    h.eq(splits[1].size, 0.25)
    h.eq(splits[1].cwd, '/right')
    -- The inner split happens on the original pane, not on the new one.
    h.eq(splits[2].dir, 'Bottom')
    h.eq(splits[2].size, 0.25)
    h.eq(splits[2].cwd, '/lower')
    h.eq(splits[2].on, splits[1].on)
    h.eq(splits[1].new ~= splits[2].new, true)
end)

h.it('restores the manual title, the colour and the zoomed pane', function()
    local rec = fakes.recorder()
    local colors = {}

    restore.build(fakes.mux(rec, {}), { {
        workspace = 'main',
        tabs = { {
            title = 'PipeHealth', color = '#a9b665', is_active = true,
            layout = {
                kind = 'split', dir = 'Right', ratio = 0.25,
                a = leaf('/left'), b = leaf('/right', true),
            },
        } },
    } }, ctx(colors))

    local ops = {}
    for _, call in ipairs(rec.calls) do table.insert(ops, call.op) end
    h.eq(ops, {
        'spawn_window', 'split', 'set_title', 'activate_pane', 'set_zoomed', 'activate_tab',
    })

    local titled
    for _, call in ipairs(rec.calls) do
        if call.op == 'set_title' then titled = call end
    end
    h.eq(titled.title, 'PipeHealth')
    h.eq(colors[tostring(titled.tab)], '#a9b665')
end)

h.it('restores several windows, their workspaces and the active tab of each', function()
    local rec = fakes.recorder()

    restore.build(fakes.mux(rec, {}), {
        {
            workspace = 'main',
            tabs = {
                { is_active = false, layout = leaf('/a') },
                { is_active = true,  layout = leaf('/b') },
            },
        },
        {
            workspace = 'homelab',
            tabs = { { is_active = true, layout = leaf('/c') } },
        },
    }, ctx({}))

    local spawned_windows, spawned_tabs, activated = {}, {}, {}
    for _, call in ipairs(rec.calls) do
        if call.op == 'spawn_window' then table.insert(spawned_windows, call.workspace) end
        if call.op == 'spawn_tab' then table.insert(spawned_tabs, call.cwd) end
        if call.op == 'activate_tab' then table.insert(activated, call.tab) end
    end

    h.eq(spawned_windows, { 'main', 'homelab' })
    h.eq(spawned_tabs, { '/b' })
    h.eq(#activated, 2)
end)

h.it('falls back to home when a saved directory is gone', function()
    local exists = function(path) return path == '/still/here' end

    h.eq(restore.resolve_cwd('/still/here', exists, '/home/wolf'), '/still/here')
    h.eq(restore.resolve_cwd('/deleted', exists, '/home/wolf'), '/home/wolf')
    h.eq(restore.resolve_cwd(nil, exists, '/home/wolf'), '/home/wolf')
end)

h.it('hands every restored pane its own last command', function()
    local rec = fakes.recorder()
    local left = { kind = 'cmd', text = 'nvim', at = 5 }
    local right = { kind = 'cmd', text = 'make test', at = 6 }

    restore.build(fakes.mux(rec, {}), { {
        workspace = 'main',
        tabs = {
            { is_active = true, layout = {
                kind = 'split', dir = 'Right', ratio = 0.5,
                a = { kind = 'leaf', cwd = '/a', zoomed = false, last = left },
                b = { kind = 'leaf', cwd = '/b', zoomed = false, last = right },
            } },
            { is_active = false, layout = {
                kind = 'leaf', cwd = '/c', zoomed = false,
                last = { kind = 'cmd', text = 'codex', at = 7 },
            } },
        },
    } }, ctx({}))

    local by_op = {}
    for _, call in ipairs(rec.calls) do by_op[call.op] = call end

    h.eq(by_op.spawn_window.env, { WEZTERM_RESTORE_CMD = 'nvim' })
    h.eq(by_op.split.env, { WEZTERM_RESTORE_CMD = 'make test' })
    h.eq(by_op.spawn_tab.env, { WEZTERM_RESTORE_CMD = 'codex resume --last' })
    -- wezterm applies set_environment_variables only to a pane given explicit
    -- args, and ignores cwd for such a pane: the shell changes directory itself
    -- (both measured).
    h.eq(by_op.spawn_window.args, { '/usr/bin/env', '-C', '/a', '/usr/bin/fish' })
    h.eq(by_op.split.args, { '/usr/bin/env', '-C', '/b', '/usr/bin/fish' })
    h.eq(by_op.spawn_tab.args, { '/usr/bin/env', '-C', '/c', '/usr/bin/fish' })
end)

h.it('spawns a pane without a last command with no extra environment', function()
    local rec = fakes.recorder()

    restore.build(fakes.mux(rec, {}), { {
        workspace = 'main',
        tabs = { { is_active = true, layout = leaf('/home/wolf/code') } },
    } }, ctx({}))

    h.eq(rec.calls[1].env, nil)
    h.eq(rec.calls[1].args, nil)
end)

-- Without the seed the first tick after a restore would write the leaf back
-- with no command, and a second restart before Enter would lose it.
h.it('seeds each restored command under the new pane id', function()
    local rec = fakes.recorder()
    local seeds = {}
    local c = ctx({})
    c.seed = function(pane_id, last) seeds[tostring(pane_id)] = last end
    local left = { kind = 'cmd', text = 'nvim', at = 5 }
    local right = { kind = 'claude', session_id = 'abc', skip_perms = false, at = 6 }

    restore.build(fakes.mux(rec, {}), { {
        workspace = 'main',
        tabs = { { is_active = true, layout = {
            kind = 'split', dir = 'Bottom', ratio = 0.3,
            a = { kind = 'leaf', cwd = '/a', zoomed = false, last = left },
            b = { kind = 'leaf', cwd = '/b', zoomed = false, last = right },
        } } },
    } }, c)

    local spawn, split = rec.calls[1], rec.calls[2]
    h.eq(spawn.op, 'spawn_window')
    h.eq(split.op, 'split')
    h.eq(seeds, { [tostring(spawn.pane)] = left, [tostring(split.new)] = right })
end)

-- Builds windows, tabs and panes from a session model.
--
-- The mux is passed in rather than required, so the module is unit-testable
-- with a fake that records every call.
--
-- Measured on a real wezterm: pane:split { size = r } gives the NEW pane the
-- share r of the container, and the new pane lands on the side named by
-- direction. The model stores exactly that number.

local lastcmd = require 'session.lastcmd'

local M = {}

local function first_leaf(node)
    if node.kind == 'leaf' then return node end
    return first_leaf(node.a)
end

-- set_environment_variables reaches a pane only when it is spawned with
-- explicit args; with default_prog wezterm drops it. With explicit args, in
-- turn, wezterm ignores cwd and starts the pane in the directory of the pane
-- it was spawned from (both measured on wezterm 20261127_091011_1026152a), so
-- the shell is started through `env -C`. Panes without a command keep
-- spawning exactly as before.
local function with_last(opts, leaf, ctx)
    local env = lastcmd.restore_env(leaf.last)
    if env then
        local args = { '/usr/bin/env', '-C', opts.cwd }
        for _, a in ipairs(ctx.shell) do args[#args + 1] = a end
        opts.args = args
        opts.set_environment_variables = env
    end
    return opts
end

local function replay(pane, node, ctx, state)
    if node.kind == 'leaf' then
        if node.last then ctx.seed(pane:pane_id(), node.last) end
        if node.zoomed then state.zoom_pane = pane end
        return
    end
    local leaf = first_leaf(node.b)
    local created = pane:split(with_last({
        direction = node.dir,
        size = node.ratio,
        cwd = ctx.resolve_cwd(leaf.cwd),
    }, leaf, ctx))
    replay(pane, node.a, ctx, state)
    replay(created, node.b, ctx, state)
end

local function apply_tab(tab, pane, model, ctx)
    local state = {}
    replay(pane, model.layout, ctx, state)

    if model.title then tab:set_title(model.title) end
    if model.color then ctx.set_color(tab:tab_id(), model.color) end
    if state.zoom_pane then
        state.zoom_pane:activate()
        tab:set_zoomed(true)
    end
end

function M.build(mux, windows, ctx)
    local created = {}
    for _, w in ipairs(windows) do
        local first = w.tabs[1]
        local first_pane_leaf = first_leaf(first.layout)
        local tab, pane, win = mux.spawn_window(with_last({
            workspace = w.workspace,
            cwd = ctx.resolve_cwd(first_pane_leaf.cwd),
        }, first_pane_leaf, ctx))
        apply_tab(tab, pane, first, ctx)
        local active = first.is_active and tab or nil

        for i = 2, #w.tabs do
            local model = w.tabs[i]
            local leaf = first_leaf(model.layout)
            local t, p = win:spawn_tab(with_last({ cwd = ctx.resolve_cwd(leaf.cwd) }, leaf, ctx))
            apply_tab(t, p, model, ctx)
            if model.is_active then active = t end
        end

        if active then active:activate() end
        table.insert(created, win)
    end
    return created
end

-- A repository that has been moved or deleted must not stop its tab from
-- opening: the tab comes back in the home directory instead.
function M.resolve_cwd(cwd, dir_exists, home)
    if cwd and dir_exists(cwd) then return cwd end
    return home
end

return M

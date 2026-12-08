-- Reads the whole mux into a plain model table.
--
-- The mux is passed in rather than required, so the module is unit-testable
-- with a fake. Tabs and windows carry no identifiers: colours and titles are
-- applied to whatever tab id the restore happens to create, so position in the
-- snapshot is identity enough.

local layout = require 'session.layout'

local M = {}

local function pane_cwd(pane)
    local ok, url = pcall(function() return pane:get_current_working_dir() end)
    if not ok or url == nil then return nil end
    if type(url) == 'string' then return url end
    return url.file_path
end

-- wezterm reports the pane's directory from the process running in it, and
-- Claude can change its own (its code does so when entering or leaving a git
-- worktree). A pane running Claude is therefore saved in the directory the
-- session was started in, which is where `--resume` has to run.
local function leaf_cwd(pane, last)
    if last and last.kind == 'claude' and type(last.cwd) == 'string' and last.cwd ~= '' then
        return last.cwd
    end
    return pane_cwd(pane)
end

local function to_model(node, ctx)
    if node.kind == 'leaf' then
        local last = ctx.last_for(node.rect.pane)
        return {
            kind = 'leaf',
            cwd = leaf_cwd(node.rect.pane, last),
            zoomed = node.rect.is_zoomed or false,
            last = last,
        }
    end
    return {
        kind = 'split',
        dir = node.dir,
        ratio = node.ratio,
        a = to_model(node.a, ctx),
        b = to_model(node.b, ctx),
    }
end

local function tab_model(info, ctx)
    local tab = info.tab

    local rects = tab:panes_with_info()
    local tree = layout.build(rects)
    if not tree then
        ctx.log('session: layout not representable as splits, keeping first pane only')
        tree = { kind = 'leaf', rect = rects[1] }
    end

    local title = tab:get_title()
    if title == '' then title = nil end

    return {
        title = title,
        color = ctx.colors[tostring(tab:tab_id())],
        is_active = info.is_active,
        layout = to_model(tree, ctx),
    }
end

local function is_focused(win)
    local ok, gui = pcall(function() return win:gui_window() end)
    if not ok or gui == nil then return false end
    local ok2, focused = pcall(function() return gui:is_focused() end)
    return ok2 and focused or false
end

function M.capture(mux, ctx)
    local windows = {}
    for _, win in ipairs(mux.all_windows()) do
        -- String key: in production this table lives in wezterm.GLOBAL, which
        -- keeps values in its own representation and need not preserve the
        -- type of a numeric key.
        local id = tostring(win:window_id())
        local focused = is_focused(win)
        if focused then ctx.last_active[id] = ctx.now end

        local tabs = {}
        for _, info in ipairs(win:tabs_with_info()) do
            table.insert(tabs, tab_model(info, ctx))
        end

        table.insert(windows, {
            workspace = win:get_workspace(),
            is_focused = focused,
            last_active = ctx.last_active[id],
            tabs = tabs,
        })
    end
    return { version = 1, saved_at = ctx.now, windows = windows }
end

-- Fingerprint of everything worth persisting. Snapshot and activity timestamps
-- are excluded on purpose: including them would rewrite the file every tick.
-- The time of a pane's last command is included: it changes per command, not
-- per tick. Ratios are
-- rounded to 1% so resizing the window does not count as a change. Focus is
-- included even though it is not restored: last_active rides on it, and
-- without it moving between windows would never reach the file at all.
local function fingerprint_node(node, out)
    if node.kind == 'leaf' then
        local last = node.last
        out[#out + 1] = 'L:' .. tostring(node.cwd) .. ':' .. tostring(node.zoomed) .. ':'
            .. (last and (tostring(last.kind) .. '@' .. string.format('%.0f', last.at)) or '-')
        return
    end
    out[#out + 1] = string.format('S:%s:%.2f', node.dir, node.ratio)
    fingerprint_node(node.a, out)
    fingerprint_node(node.b, out)
    out[#out + 1] = 'E'
end

function M.fingerprint(model)
    local out = {}
    for i, w in ipairs(model.windows) do
        out[#out + 1] = string.format('W%d:%s:%s', i, tostring(w.workspace),
            tostring(w.is_focused))
        for _, t in ipairs(w.tabs) do
            out[#out + 1] = string.format('T:%s:%s:%s',
                tostring(t.title), tostring(t.color), tostring(t.is_active))
            fingerprint_node(t.layout, out)
        end
    end
    return table.concat(out, '|')
end

return M

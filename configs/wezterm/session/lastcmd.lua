-- The last command of a pane: where it comes from, which source wins, and what
-- goes back into the prompt when the pane is rebuilt.
--
-- Pure Lua: no wezterm API, so it is unit-testable under luajit.

local M = {}

-- `codex --help`, Codex CLI 0.154.0, aliases included. Anything else after
-- `codex` is an option or a prompt, i.e. an interactive start.
local CODEX_SUBCOMMANDS = {
    agents = true, exec = true, e = true, review = true, login = true, logout = true,
    mcp = true, plugin = true, ['app-server'] = true, ['remote-control'] = true,
    completion = true, update = true, doctor = true, sandbox = true, debug = true,
    apply = true, a = true, resume = true, queue = true, archive = true, delete = true,
    ['migrate-rollouts'] = true, unarchive = true, fork = true, cloud = true,
    ['exec-server'] = true, features = true, help = true,
}

function M.decode_user_var(value)
    if type(value) ~= 'string' then return nil end
    local at, text = value:match('^(%d+)\t(.*)$')
    if at == nil or text == '' then return nil end
    return { kind = 'cmd', text = text, at = tonumber(at) }
end

local function beats(a, b)
    if b == nil then return true end
    if a.at ~= b.at then return a.at > b.at end
    return a.kind == 'claude' and b.kind ~= 'claude'
end

function M.newest(...)
    local best
    for i = 1, select('#', ...) do
        local c = select(i, ...)
        if type(c) == 'table' and type(c.at) == 'number' and beats(c, best) then
            best = c
        end
    end
    return best
end

-- fish quoting: inside single quotes only \ and ' are special.
local function quote(s)
    if s:match('^[%w/._+-]+$') then return s end
    return "'" .. s:gsub('\\', '\\\\'):gsub("'", "\\'") .. "'"
end

-- Returns the words before `codex` (its environment, e.g. CODEX_HOME), or nil
-- when the command is not an interactive codex start.
local function interactive_codex_prefix(text)
    local words = {}
    for w in text:gmatch('%S+') do words[#words + 1] = w end
    local i = 1
    if words[i] == 'env' then i = i + 1 end
    while words[i] and words[i]:match('^[%a_][%w_]*=') do i = i + 1 end
    if words[i] ~= 'codex' then return nil end
    local sub = words[i + 1]
    if sub ~= nil and CODEX_SUBCOMMANDS[sub] then return nil end
    return table.concat(words, ' ', 1, i - 1) .. (i > 1 and ' ' or '')
end

function M.command_for(last)
    if type(last) ~= 'table' then return nil end
    if last.kind == 'cmd' and type(last.text) == 'string' then
        local prefix = interactive_codex_prefix(last.text)
        if prefix then return prefix .. 'codex resume --last' end
        return last.text
    end
    if last.kind == 'claude' and type(last.session_id) == 'string' and last.session_id ~= '' then
        local parts = {}
        if type(last.config_dir) == 'string' and last.config_dir ~= '' then
            parts[#parts + 1] = 'env CLAUDE_CONFIG_DIR=' .. quote(last.config_dir)
        end
        parts[#parts + 1] = 'claude'
        if last.skip_perms then parts[#parts + 1] = '--dangerously-skip-permissions' end
        parts[#parts + 1] = '--resume ' .. quote(last.session_id)
        return table.concat(parts, ' ')
    end
    return nil
end

-- The variable is read by the fish_prompt handler in conf.d/wezterm.fish.
function M.restore_env(last)
    local cmd = M.command_for(last)
    if cmd == nil then return nil end
    return { WEZTERM_RESTORE_CMD = cmd }
end

-- wezterm.GLOBAL hands a stored table back as userdata, which newest() would
-- drop, so a seed is kept there as a JSON string.
function M.seed_store(slots, encode, decode)
    return {
        put = function(pane_id, last) slots[tostring(pane_id)] = encode(last) end,
        get = function(pane_id)
            local s = slots[tostring(pane_id)]
            if type(s) ~= 'string' then return nil end
            local ok, v = pcall(decode, s)
            if ok and type(v) == 'table' then return v end
            return nil
        end,
    }
end

-- deps.read_agent(pane_id) and deps.read_seed(pane_id) return a record or nil.
function M.for_pane(pane, deps)
    local id = pane:pane_id()

    local from_shell
    local ok, vars = pcall(function() return pane:get_user_vars() end)
    if ok and type(vars) == 'table' then
        from_shell = M.decode_user_var(vars.wezterm_last_cmd)
    end

    local agent = deps.read_agent(id)
    if type(agent) ~= 'table' or agent.kind ~= 'claude'
        or type(agent.session_id) ~= 'string' or agent.session_id == '' then
        agent = nil
    end

    return M.newest(from_shell, agent, deps.read_seed(id))
end

return M

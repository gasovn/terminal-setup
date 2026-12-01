local h = require 'harness'
local fakes = require 'fakes'
local lastcmd = require 'session.lastcmd'

local SID = '985e8e83-202c-4cd2-9c32-006a48c2926d'

h.it('decodes the shell user var into a command record', function()
    h.eq(lastcmd.decode_user_var('1700000000000\tls -lha'),
         { kind = 'cmd', text = 'ls -lha', at = 1700000000000 })
end)

h.it('keeps a multi-line command whole', function()
    h.eq(lastcmd.decode_user_var('5\techo a\necho b').text, 'echo a\necho b')
end)

h.it('rejects a user var without a timestamp or a command', function()
    h.eq(lastcmd.decode_user_var('ls -lha'), nil)
    h.eq(lastcmd.decode_user_var('5\t'), nil)
    h.eq(lastcmd.decode_user_var(nil), nil)
end)

h.it('picks the record with the latest timestamp', function()
    local old = { kind = 'cmd', text = 'ls', at = 1 }
    local new = { kind = 'cmd', text = 'git status', at = 2 }
    h.eq(lastcmd.newest(old, nil, new), new)
end)

-- A tie is unlikely at millisecond precision (the hook fires after claude has started),
-- but if one happens the hook's record must win: it carries the session id.
h.it('prefers the claude record on a timestamp tie', function()
    local cmd = { kind = 'cmd', text = 'claude', at = 7 }
    local agent = { kind = 'claude', session_id = SID, at = 7 }
    h.eq(lastcmd.newest(cmd, agent), agent)
    h.eq(lastcmd.newest(agent, cmd), agent)
end)

h.it('ignores records without a numeric timestamp', function()
    h.eq(lastcmd.newest({ kind = 'cmd', text = 'x' }, nil), nil)
end)

h.it('gives a plain command back verbatim', function()
    h.eq(lastcmd.command_for({ kind = 'cmd', text = 'ls -lha', at = 1 }), 'ls -lha')
end)

h.it('turns an interactive codex start into resume --last', function()
    for _, text in ipairs({ 'codex', 'codex "fix the build"', 'codex -m gpt-5.5' }) do
        h.eq(lastcmd.command_for({ kind = 'cmd', text = text, at = 1 }),
             'codex resume --last', text)
    end
end)

h.it('keeps the environment prefix of a codex start (its profile)', function()
    for text, want in pairs({
        ['env FOO=1 codex'] = 'env FOO=1 codex resume --last',
        ['OPENAI_LOG=debug codex'] = 'OPENAI_LOG=debug codex resume --last',
        ['env CODEX_HOME=$HOME/.cache/x/codex codex'] =
            'env CODEX_HOME=$HOME/.cache/x/codex codex resume --last',
    }) do
        h.eq(lastcmd.command_for({ kind = 'cmd', text = text, at = 1 }), want, text)
    end
end)

h.it('keeps codex subcommands verbatim', function()
    for _, text in ipairs({ 'codex exec "run tests"', 'codex resume ' .. SID,
                            'codex review', 'codex e "x"' }) do
        h.eq(lastcmd.command_for({ kind = 'cmd', text = text, at = 1 }), text)
    end
end)

h.it('builds a claude resume command with profile and permissions', function()
    h.eq(lastcmd.command_for({
        kind = 'claude', config_dir = '/home/wolf/homelab/claude/',
        skip_perms = true, session_id = SID, at = 1,
    }), 'env CLAUDE_CONFIG_DIR=/home/wolf/homelab/claude/ claude '
        .. '--dangerously-skip-permissions --resume ' .. SID)
end)

h.it('builds a claude resume command for the global profile', function()
    h.eq(lastcmd.command_for({ kind = 'claude', skip_perms = false, session_id = SID, at = 1 }),
         'claude --resume ' .. SID)
end)

h.it('quotes a profile directory that the shell would split', function()
    h.eq(lastcmd.command_for({
        kind = 'claude', config_dir = "/tmp/my profile/it's", skip_perms = false,
        session_id = SID, at = 1,
    }), [[env CLAUDE_CONFIG_DIR='/tmp/my profile/it\'s' claude --resume ]] .. SID)
end)

h.it('escapes a backslash inside a quoted profile directory', function()
    h.eq(lastcmd.command_for({
        kind = 'claude', config_dir = "/tmp/a\\b c", skip_perms = false,
        session_id = SID, at = 1,
    }), [[env CLAUDE_CONFIG_DIR='/tmp/a\\b c' claude --resume ]] .. SID)
end)

h.it('gives nothing for a claude record without a session id', function()
    h.eq(lastcmd.command_for({ kind = 'claude', skip_perms = true, at = 1 }), nil)
    h.eq(lastcmd.command_for(nil), nil)
end)

h.it('hands the command to the pane through WEZTERM_RESTORE_CMD', function()
    h.eq(lastcmd.restore_env({ kind = 'cmd', text = 'nvim', at = 1 }),
         { WEZTERM_RESTORE_CMD = 'nvim' })
    h.eq(lastcmd.restore_env(nil), nil)
end)

local function deps(agent, seed)
    return {
        read_agent = function() return agent end,
        read_seed = function(pane_id) if pane_id == 4 then return seed end end,
    }
end

h.it('takes the shell command when it is newer than the agent record', function()
    local pane = fakes.pane(fakes.recorder(), 4, '/a')
    pane.user_vars = { wezterm_last_cmd = '20\tgit status' }
    local agent = { kind = 'claude', session_id = SID, skip_perms = true, at = 10 }

    h.eq(lastcmd.for_pane(pane, deps(agent)), { kind = 'cmd', text = 'git status', at = 20 })
end)

h.it('takes the agent record when claude started after the last command', function()
    local pane = fakes.pane(fakes.recorder(), 4, '/a')
    pane.user_vars = { wezterm_last_cmd = '10\tclaude' }
    local agent = { kind = 'claude', session_id = SID, skip_perms = true, at = 11 }

    h.eq(lastcmd.for_pane(pane, deps(agent)), agent)
end)

h.it('ignores an agent record without a session id', function()
    local pane = fakes.pane(fakes.recorder(), 4, '/a')
    pane.user_vars = { wezterm_last_cmd = '10\tls' }
    local agent = { kind = 'claude', skip_perms = true, at = 20 }

    h.eq(lastcmd.for_pane(pane, deps(agent)), { kind = 'cmd', text = 'ls', at = 10 })
end)

h.it('falls back to the seed left by a restore', function()
    local pane = fakes.pane(fakes.recorder(), 4, '/a')
    local seed = { kind = 'cmd', text = 'nvim', at = 3 }

    h.eq(lastcmd.for_pane(pane, deps(nil, seed)), seed)
end)

h.it('ignores an agent file that is not a claude record', function()
    local pane = fakes.pane(fakes.recorder(), 4, '/a')
    h.eq(lastcmd.for_pane(pane, deps({ kind = 'cmd', text = 'x', at = 9 })), nil)
end)

-- Stands in for json_encode/json_parse: luajit has no JSON, and the store only
-- needs a string that decodes back to the same record.
local function codec()
    local box = {}
    return function(v) box[#box + 1] = v; return 'ref' .. #box end,
           function(s)
               local v = box[tonumber(s:match('^ref(%d+)$'))]
               if v == nil then error('bad ref') end
               return v
           end
end

h.it('stores a seed as a string and reads it back', function()
    local slots = {}
    local encode, decode = codec()
    local seeds = lastcmd.seed_store(slots, encode, decode)
    local last = { kind = 'cmd', text = 'nvim', at = 3 }

    seeds.put(12, last)

    h.eq(type(slots['12']), 'string')
    h.eq(seeds.get(12), last)
end)

h.it('gives nothing for a pane without a seed', function()
    local encode, decode = codec()
    h.eq(lastcmd.seed_store({}, encode, decode).get(12), nil)
end)

h.it('gives nothing for a seed that does not decode', function()
    local encode, decode = codec()
    h.eq(lastcmd.seed_store({ ['12'] = 'garbage' }, encode, decode).get(12), nil)
end)

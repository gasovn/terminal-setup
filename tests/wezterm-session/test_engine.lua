local h = require 'harness'
local engine_mod = require 'session.engine'

local function fake_store()
    local store = { writes = 0, rotations = 0, saved = nil, model = nil }
    function store:write(model) self.writes = self.writes + 1; self.model = model; return true end
    function store:read() return self.saved end
    function store:rotate() self.rotations = self.rotations + 1; self.saved = nil; return true end
    return store
end

local function fake_snapshot(state)
    return {
        capture = function() return { version = 1, windows = state.windows } end,
        fingerprint = function(model) return #model.windows .. ':' .. state.marker end,
    }
end

local function new_engine(store, state, on_arm)
    return engine_mod.new {
        mux = {},
        store = store,
        snapshot = fake_snapshot(state),
        restore = { build = function() state.built = true end },
        ctx = {},
        now = function() return 1000 end,
        log = function() end,
        on_arm = on_arm,
    }
end

h.it('writes nothing before the restore question is answered', function()
    local store, state = fake_store(), { windows = { {} }, marker = 'a' }
    local eng = new_engine(store, state)

    eng:tick()
    eng:tick()

    h.eq(store.writes, 0)
end)

h.it('writes once per change after being armed', function()
    local store, state = fake_store(), { windows = { {} }, marker = 'a' }
    local eng = new_engine(store, state)
    eng:arm()

    h.eq(eng:tick(), true)
    h.eq(eng:tick(), false)
    state.marker = 'b'
    h.eq(eng:tick(), true)
    h.eq(store.writes, 2)
end)

h.it('arms itself after restoring', function()
    local store, state = fake_store(), { windows = { {} }, marker = 'a' }
    local eng = new_engine(store, state)

    eng:restore_windows({ { workspace = 'main', tabs = {} } })

    h.eq(state.built, true)
    h.eq(eng:tick(), true)
end)

h.it('rotates the snapshot aside and arms itself on start clean', function()
    local store, state = fake_store(), { windows = { {} }, marker = 'a' }
    store.saved = { version = 1, windows = {} }
    local eng = new_engine(store, state)

    eng:start_clean()

    h.eq(store.rotations, 1)
    h.eq(eng:tick(), true)
end)

h.it('reports arming through on_arm so it can outlive a config reload', function()
    local store, state, armed = fake_store(), { windows = { {} }, marker = 'a' }, 0
    local eng = new_engine(store, state, function() armed = armed + 1 end)

    h.eq(armed, 0)
    eng:arm()

    h.eq(armed, 1)
end)

h.it('reports arming through on_arm after restoring and on start clean', function()
    local store, state, armed = fake_store(), { windows = { {} }, marker = 'a' }, 0
    local eng = new_engine(store, state, function() armed = armed + 1 end)

    eng:restore_windows({ { workspace = 'main', tabs = {} } })
    eng:start_clean()

    h.eq(armed, 2)
end)

h.it('reports a failed capture instead of dying', function()
    local store, logged = fake_store(), {}
    local eng = engine_mod.new {
        mux = {},
        store = store,
        snapshot = {
            capture = function() error('mux exploded') end,
            fingerprint = function() return '' end,
        },
        restore = { build = function() end },
        ctx = {},
        now = function() return 1000 end,
        log = function(msg) table.insert(logged, msg) end,
    }
    eng:arm()

    h.eq(eng:tick(), false)
    h.eq(#logged, 1)
    h.eq(store.writes, 0)
end)

h.it('moves the previous snapshot aside before rebuilding windows', function()
    local store, state = fake_store(), { windows = { {} }, marker = 'a' }
    store.saved = { version = 1, windows = { {}, {}, {} } }
    local eng = new_engine(store, state)

    eng:restore_windows({ { workspace = 'main', tabs = {} } })

    h.eq(store.rotations, 1)
end)

local function engine_with_build(store, build)
    return engine_mod.new {
        mux = {},
        store = store,
        snapshot = fake_snapshot({ windows = { {} }, marker = 'a' }),
        restore = { build = build },
        ctx = {},
        now = function() return 1000 end,
        log = function() end,
    }
end

h.it('reports a restore that threw, and still keeps the snapshot', function()
    local store = fake_store()
    local eng = engine_with_build(store, function() error('mux exploded') end)

    h.eq(eng:restore_windows({ { workspace = 'main', tabs = {} } }), false)
    h.eq(store.rotations, 1)
end)

h.it('reports a restore that built no windows at all', function()
    local store = fake_store()
    local eng = engine_with_build(store, function() return {} end)

    h.eq(eng:restore_windows({ { workspace = 'main', tabs = {} } }), false)
end)

h.it('waits with closing the bootstrap while it is the only window on screen', function()
    h.eq(engine_mod.bootstrap_close_decision(1, 20), 'wait')
end)

h.it('closes the bootstrap once the restored window is on screen', function()
    h.eq(engine_mod.bootstrap_close_decision(2, 20), 'close')
end)

h.it('keeps the bootstrap rather than leaving no terminal at all', function()
    h.eq(engine_mod.bootstrap_close_decision(1, 0), 'keep')
end)

h.it('treats an unknown window count as a reason to wait', function()
    h.eq(engine_mod.bootstrap_close_decision(nil, 5), 'wait')
    h.eq(engine_mod.bootstrap_close_decision(nil, 0), 'keep')
end)

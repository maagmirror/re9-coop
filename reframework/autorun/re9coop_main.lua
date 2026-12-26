-- RE9 Co-op: online co-op for Resident Evil Requiem over Steam
--
-- Your Steam friend appears in your game as a fully posed character (their own costume, every move
-- they make, their gun, its muzzle flash, sounds and flashlight), and you appear in theirs. Enemies,
-- doors, pickups, gimmick states, story steps and chapters are shared, the item box is one box for
-- both, and the guest's game saves when the host's does. Steam lobby + peer-to-peer through Steam's
-- relay network.
--
-- Needs REFramework and reframework/plugins/re9coop_net.dll (the Steam part).
-- Menu: REFramework (Insert) -> Script Generated UI -> "RE9 Co-op (online)".
--
-- How it works: each section below starts with its own notes.
-- * Players: each game reads its own player's skeleton (68 joints) after animation and sends it 20
--   times a second (~600 bytes). The other game builds a "puppet" from the same montage parts and
--   skeleton file and plays the pose back through a small buffer.
-- * Enemies: each one is run by the player it's closest to; the other game spawns a copy, switches
--   its AI off and poses it from the runner's data; damage dealt to a copy goes to the runner.

local VERSION = "0.17.2-mod73" -- modified build: see README (bump on every change so both players can tell)
local PROTO = 22
local CONFIG_FILE = "re9coop_config.json"
local TAG = "[re9coop] "

local net = re9coop_net

-------------------------------------------------------------------------------------------------
-- config
-------------------------------------------------------------------------------------------------
local cfg = {
    send_hz = 30,             -- pose packets per second
    interp_delay = 0.08,      -- seconds of buffering for smooth playback
    nametags = true,
    loopback_side = 1.0,      -- self test: where your echo stands, relative to you (m)
    loopback_ahead = 2.5,
    loopback_face = true,     -- self test: the echo faces you (mirror) instead of copying your heading
    loopback_delay_ms = 150,  -- self test: simulated one-way latency
    shot_fx = true,           -- partner's muzzle flash light and gun sounds
    shot_trail = true,        -- (mod57) a short line from the partner's gun to where the bullet lands
    body_sounds = true,       -- partner's footsteps, clothes, breathing: the sounds of their body
    flash_power = 2000,       -- muzzle flash light (the game's own flashlight fill light is 100)
    flash_radius = 5.0,
    torch_level = 0.5,        -- (mod63) the partner's flashlight as we see it, of its real brightness
    enemy_sync = true,        -- share the host's enemies
    npc_sync = true,          -- guests show the host's NPC companions (the host's game runs them)
    enemy_hz = 15,            -- enemy updates per second (host)
    enemy_posed = 4,          -- how many enemies nearest to the guest get their full skeleton
    world_sync = true,        -- share door pushes and pickups
    elevators = true,         -- (mod68) one rides an elevator, the partner nearby is taken along
    gimmick_sync = true,      -- share gimmick states (locks, puzzles, switches, used keys)
    story_sync = true,        -- share story progress (level flow steps); experimental
    follow_host = true,       -- the guest goes to the host's chapter
    fresh_join = true,        -- the guest joins from the main menu into a co-op playthrough (own saves untouched)
    box_sync = true,          -- one item box for both players
    -- (mod48) the host's game autosaves every 10 minutes in co-op. (mod53) Off unless ticked: the game saves at
    -- its own checkpoints, this one between two story steps, over the game's Auto slot (Chap3_05, 2026-12-22).
    host_autosave2 = false,
    save_with_host = true,    -- the guest's game autosaves whenever the host's game saves
    revive = true,            -- a lethal hit downs you while your partner is with you; they get you up
    pickups_for_both = true,
    host_runs_all = false, -- (mod37, was mod32's host_enemies) the host's game runs every enemy it has. Off: an
                           -- enemy is run by the nearer player's game, the only one where it hunts that player
    cut_gather2 = false, -- (mod23) a partner's story cutscene brings us next to them (mod33: off; it plays when we get there)
    recipe_sync = true,       -- a crafting recipe one player unlocks is unlocked for both
    respawn_at_partner = true, -- down and not got up in time: you come to next to your partner
    skip_together = true,     -- a cutscene one player skips is skipped for the other too
    partner_marker = true,    -- the partner on the map and at the screen edge when out of sight
    share_drops = true,       -- what an enemy drops is there for both (one copy, unless each picks their own)
    public_lobby = false,     -- anyone with the lobby ID can join (otherwise friends and invitees)
    auto_rejoin = true,       -- a session that drops (or a game that crashed) is picked up again
    auto_join = true,         -- (mod56) at the main menu: into the session of a friend we've played with, by itself
    auto_host = true,         -- (mod56) whoever hosted in the last 24 h hosts again on loading a save (Leave ends it)
    partners = {},            -- (mod56) hosts we've joined: { { id = Steam ID, name = }, ... }
    last_host = "",           -- the last session: the host's Steam ID, its lobby, ours?, when (os.time)
    last_lobby = "",
    last_was_host = false,
    last_t = 0,
    char_pref = "auto",       -- character selection: "auto" (chapter story), "cp_A000" (Leon), "cp_A100" (Grace)
    debug_log = true,         -- (modified build) write reframework/data/re9coop_debug.log (doors, enemies)
    char_swap = false,        -- (modified build) allow the Leon / Grace swap at all: it switches on whole other
                              -- chapters in the running scene and builds the player's units by hand (crash risk)
    perspective = "auto",     -- control mode: "auto" (game default), "fps" (first person), "tps" (third person)
    partner_hud = true,       -- top-right partner card (character, HP, status)
    title_coop_menu = true,   -- "Co-op" entry and 3D lobby on the title screen
    direct_port = 27450,      -- direct connection (no Steam): the UDP port the host listens on
    direct_addr = "",         -- direct connection: the host's address last joined ("26.1.2.3" or "26.1.2.3:27450")
    direct_name = "",         -- direct connection: the name others see ("" = Steam name, else Windows user name)
    last_direct = false,      -- the last session was a direct one
}

local function load_cfg()
    if fs.read(CONFIG_FILE) == "" then return end
    local ok, t = pcall(json.load_file, CONFIG_FILE)
    if ok and type(t) == "table" then
        for k, v in pairs(t) do
            if cfg[k] ~= nil and type(v) == type(cfg[k]) then cfg[k] = v end
        end
    end
end

local function save_cfg()
    pcall(json.dump_file, CONFIG_FILE, cfg)
end

load_cfg()

-------------------------------------------------------------------------------------------------
-- engine handles
-------------------------------------------------------------------------------------------------
local T_GO = sdk.find_type_definition("via.GameObject")
local M_GO_CREATE = T_GO:get_method("create(System.String)")
local M_GO_DESTROY = T_GO:get_method("destroy(via.GameObject)")
local TYPE_MESH = sdk.typeof("via.render.Mesh")
local TYPE_DUMMYSKEL = sdk.typeof("via.motion.DummySkeleton")
local TYPE_SOUND = sdk.typeof("soundlib.SoundContainer")
local TYPE_POINTLIGHT = sdk.typeof("via.render.PointLight")
local TYPE_SPOTLIGHT = sdk.typeof("via.render.SpotLight")
local TYPE_LIGHTSHAFT = sdk.typeof("via.render.LightShaft")
local TYPE_LENSFLARE = sdk.typeof("via.effect.lensflare.LensflarePlayer")
local TYPE_FLASHLIGHT = sdk.typeof("app.FlashLightController")
local FLAG_FLASHLIGHT = 32
local T_APP = sdk.find_type_definition("via.Application")
local ACT = "System.Action`1<soundlib.SoundManager.RequestInfo>"
local M_SND_FULL = sdk.find_type_definition("soundlib.SoundContainer"):get_method(
    "trigger(System.UInt32, via.GameObject, via.GameObject, System.UInt32, System.Boolean, System.UInt32, via.simplewwise.CallbackType, "
    .. ACT .. ", " .. ACT .. ", " .. ACT .. ", " .. ACT .. ")")
local M_SND_AT = sdk.find_type_definition("soundlib.SoundContainer"):get_method(
    "trigger(System.UInt32, via.vec3, via.GameObject, System.UInt32, via.simplewwise.CallbackType, "
    .. ACT .. ", " .. ACT .. ", " .. ACT .. ", " .. ACT .. ")")
local M_MUZZLE = sdk.find_type_definition("app.EPVExpertMuzzleFlashCustom"):get_method(
    "play(via.GameObject, System.Nullable`1<System.Int32>)")

local recent_log = {}
local function say(fmt, ...)
    local s = string.format(fmt, ...)
    log.info(TAG .. s)
    table.insert(recent_log, 1, s)
    if #recent_log > 12 then table.remove(recent_log) end
end

-- The elements of a managed array, or nil when it can't be read. Now and then REFramework hands an
-- array over in a plain-object wrapper (one it made earlier for another object at that address); it
-- is then read through System.Array. A nil must not be taken for "empty".
local function elements(arr)
    if arr == nil then return {} end
    local ok, list = pcall(arr.get_elements, arr)
    if ok and list then return list end
    local okn, n = pcall(arr.call, arr, "get_Length")
    if not okn or type(n) ~= "number" then return nil end
    local out = {}
    for i = 0, n - 1 do
        local okv, v = pcall(arr.call, arr, "GetValue(System.Int32)", i)
        if not okv then return nil end
        out[#out + 1] = v
    end
    return out
end

local function now()
    local app = sdk.get_native_singleton("via.Application")
    if app == nil then return os.clock() end
    return sdk.call_native_func(app, T_APP, "get_UpTimeSecond")
end

local function addr(o)
    if o == nil then return 0 end
    local ok, a = pcall(o.get_address, o)
    return ok and a or 0
end

local function destroy_go(go)
    if go ~= nil then pcall(M_GO_DESTROY.call, M_GO_DESTROY, nil, go) end
end

-- via.Prefab is not a via.ResourceHolder in RE9, so REFramework's create_holder() refuses it.
-- Its layout: +0x10 PrefabResource*, +0x18 System.String path, +0x20 flags (1 = set).
-- Once set_Standby(true) is called the engine's loader keeps a raw pointer to the prefab, so a
-- prefab must never be freed (freeing one crashed the game a few seconds later): one per path,
-- held forever with add_ref_permanent and shared by every puppet. A prefab that only answers
-- get_Exist() and is never put on standby can be a normal, collectable object.
local prefab_cache = {}

local function new_prefab(path, permanent)
    local res = sdk.create_resource("via.PrefabResource", path)
    if res == nil then return nil end
    res:add_ref()
    local pf = sdk.create_instance("via.Prefab", true)
    if pf == nil then return nil end
    local s = sdk.create_managed_string(path)
    if permanent then
        pf:add_ref_permanent()
        s:add_ref_permanent()
    else
        pf, s = pf:add_ref(), s:add_ref()
    end
    pf:write_qword(0x10, res:get_address())
    pf:write_qword(0x18, s:get_address())
    pf:write_qword(0x20, 1)
    return pf
end

local function prefab_exists(path)
    if prefab_cache[path:lower()] then return true end
    local pf = new_prefab(path, false)
    return pf ~= nil and pf:call("get_Exist") == true
end

-- The prefab for a path, loading (standby) and kept forever.
local function load_prefab(path)
    local key = path:lower()
    local pf = prefab_cache[key]
    if pf == nil then
        pf = new_prefab(path, true)
        if pf == nil then return nil end
        pf:call("set_Standby", true)
        prefab_cache[key] = pf
    end
    return pf
end

local function resource_holder(res_type, holder_type, path)
    local res = sdk.create_resource(res_type, path)
    if res == nil then return nil end
    res:add_ref()
    local h = res:create_holder(holder_type)
    return h and h:add_ref() or nil
end

-------------------------------------------------------------------------------------------------
-- the local player
-------------------------------------------------------------------------------------------------
local me = {
    pc = nil, go = nil, go_addr = 0,
    joints = nil, names = nil, j_root = nil, j_hip = nil,
    chapter = "", kind = "",
    appear = nil, appear_blob = nil, appear_key = "", next_appear_check = 0,
    weapon_blob = nil, next_weapon_check = 0,
    weapon_go_addr = 0, weapon_sc = nil, player_sc = nil, sc_addr = 0,
    flashlight = nil,      -- app.FlashLightController under "PlayerFlashLightController"
}

local on_player_lost -- set below: puppets are rebuilt whenever our player object goes away
local in_cutscene -- set in the "story" section: true while a cutscene plays here

local function forget_player()
    if me.go ~= nil and on_player_lost then on_player_lost() end
    me.pc, me.go, me.go_addr = nil, nil, 0
    me.joints, me.names, me.j_root, me.j_hip = nil, nil, nil, nil
    me.weapon_go_addr, me.weapon_sc, me.player_sc, me.flashlight = 0, nil, nil, nil
    me.weapon_tr, me.wb_state = nil, nil
    me.sc_addr = 0
    me.chapter, me.kind = "", ""
    me.sc_by_mesh = {} -- (mod39) our old guns' sound containers: freed with the old scene (crash if used)
    me.guns = nil -- (mod57)
    me.gun_set, me.last_gun, me.last_gun_snd, me.want_shot_snd = nil, nil, nil, nil -- (mod40) same
end

local function read_appearance(go)
    local a = { kind = me.kind, skel = "", parts = {} }
    local ds = go:call("getComponent(System.Type)", TYPE_DUMMYSKEL)
    local h = ds and ds:call("get_SkeletonResourceHandle")
    a.skel = h and h:call("get_ResourcePath") or ""
    local c = go:call("get_Transform"):call("get_Child")
    while c do
        local cgo = c:call("get_GameObject")
        local name = cgo and cgo:call("get_Name") or ""
        if name:match("^%d%d$") then
            local mesh = cgo:call("getComponent(System.Type)", TYPE_MESH)
            local mh = mesh and mesh:call("getMesh")
            local mt = mesh and mesh:call("get_Material")
            local mp = mh and mh:call("get_ResourcePath")
            if mp and mp ~= "" then
                a.parts[#a.parts + 1] = { slot = name, mesh = mp, mat = mt and mt:call("get_ResourcePath") or "" }
            end
        end
        c = c:call("get_Next")
    end
    table.sort(a.parts, function(x, y) return x.slot < y.slot end)
    return a
end

local function appearance_key(a)
    local t = { a.kind, a.skel }
    for _, p in ipairs(a.parts) do t[#t + 1] = p.slot .. p.mesh .. p.mat end
    return table.concat(t, "|")
end

-- The weapon in hand: the player's child object matching the equipped WeaponID (or the drawn arm*
-- child in hand), with its parent joint and local transform so every weapon aligns in the puppet's hands.
local function read_weapon(pc, go)
    local ok, id = pcall(function() return pc:call("get_Common"):call("get_EquipWeaponID"):call("ToString") end)
    local want = (ok and id and id:match("^arm")) and id or nil
    local okf, fps = pcall(pc.call, pc, "get_IsFPSCharacter")
    fps = okf and fps == true
    local fallback
    local c = go:call("get_Transform"):call("get_Child")
    while c do
        local cgo = c:call("get_GameObject")
        local n = cgo and cgo:call("get_Name") or ""
        if n:match("^arm") then
            local okd, drawn = pcall(cgo.call, cgo, "get_DrawSelf")
            -- (mod25) the equipped one counts even when it isn't drawn: in first person the game draws the
            -- weapon on the first-person arms, this one stays hidden, and the partner's copy held nothing
            if want and n == want and fps then
                fallback = c
                break
            end
            if okd and drawn then
                local pj = c:call("get_ParentJoint") or "R_Wep"
                if want and n == want then
                    fallback = c
                    break
                end
                if pj == "R_Wep" or pj == "L_Wep" or pj == "R_Hand" or pj == "L_Hand" then
                    fallback = fallback or c
                end
            end
        end
        c = c:call("get_Next")
    end
    if fallback == nil then return "", "", nil, "R_Wep", 0, 0, 0, 1, 0, 0, 0 end
    local ok_cgo, cgo = pcall(fallback.call, fallback, "get_GameObject")
    if not ok_cgo or cgo == nil then return "", "", nil, "R_Wep", 0, 0, 0, 1, 0, 0, 0 end
    local mesh = cgo:call("getComponent(System.Type)", TYPE_MESH)
    local mh = mesh and mesh:call("getMesh")
    -- (mod25) a weapon whose mesh sits on a child object (its own has none): that child's. It sent an
    -- empty mesh and the partner's copy showed no weapon for these guns.
    if mh == nil then
        pcall(function()
            local cc = fallback:call("get_Child")
            while cc and mh == nil do
                local m2 = cc:call("get_GameObject"):call("getComponent(System.Type)", TYPE_MESH)
                local h2 = m2 and m2:call("getMesh")
                if h2 and (h2:call("get_ResourcePath") or "") ~= "" then mesh, mh = m2, h2 end
                cc = cc:call("get_Next")
            end
        end)
    end
    local mt = mesh and mesh:call("get_Material")
    local pj = fallback:call("get_ParentJoint") or "R_Wep"
    local ok_lp, lp = pcall(fallback.call, fallback, "get_LocalPosition")
    local ok_lr, lr = pcall(fallback.call, fallback, "get_LocalRotation")
    lp = ok_lp and lp or nil
    lr = ok_lr and lr or nil
    return mh and mh:call("get_ResourcePath") or "", mt and mt:call("get_ResourcePath") or "", cgo,
        pj ~= "" and pj or "R_Wep",
        lp and lp.x or 0, lp and lp.y or 0, lp and lp.z or 0,
        lr and lr.w or 1, lr and lr.x or 0, lr and lr.y or 0, lr and lr.z or 0
end

-- Called every frame: notices a new player object (load screens, chapter changes, character swaps).
local function refresh_player()
    local cm = sdk.get_managed_singleton("app.CharacterManager")
    local ok_pc, pc = pcall(function() return cm and cm:call("get_PlayerContextFast") end)
    local ok_go, go = pcall(function() return ok_pc and pc and pc:call("get_GameObject") or nil end)
    if not ok_go or go == nil then
        if me.go ~= nil then forget_player() end
        return false
    end
    local a = addr(go)
    -- a scene change was requested: the old player object is on its way out, leave it alone
    -- (the old object, not just its address: a new player can be made at the very same address, and was
    -- then ignored for a minute, or kept the old joints)
    if me.leaving then
        if a == me.leaving.addr and now() < me.leaving.till then
            local ok_js, js = pcall(function() return go:call("get_Transform"):call("get_Joints") end)
            local first = ok_js and js and (js:call("get_Length") or 0) > 0 and js:call("GetValue(System.Int32)", 0)
            if first == nil or first:get_address() == me.leaving.joint then return false end
            a = -1 -- a new player in the old one's place
        end
        me.leaving = nil
    end
    -- the joints we read are the player's own (checked every second; they are rebuilt with the body),
    -- and the chapter folder the player object lives in (a reset/new game can reuse the same object address)
    if a == me.go_addr and me.joints and now() >= (me.joints_check or 0) then
        me.joints_check = now() + 0.5
        local ok_js, js = pcall(function() return go:call("get_Transform"):call("get_Joints") end)
        if not ok_js or js == nil then forget_player() return false end
        local n = js:call("get_Length") or 0
        local first = n > 0 and js:call("GetValue(System.Int32)", 0) or nil
        if n ~= #me.joints or (first and me.joints[1] and first:get_address() ~= me.joints[1]:get_address()) then
            a = -1
        elseif not (me.charsel_swapped and me.charsel_swapped()) then
            local ok_f, folder = pcall(go.call, go, "get_Folder")
            local path = ok_f and folder and folder:call("get_Path") or ""
            local fchap = path:match("^MainGame/([^/]+)") or path
            local want = me.charsel_chapter and me.charsel_chapter(fchap) or fchap -- (mod39) as it is set below
            if fchap ~= "" and me.chapter ~= "" and want ~= me.chapter then a, me.redetect_folder = -1, true end
        end
    end
    -- (mod39) the same object again at most every 5 s (a check that can't settle mustn't loop)
    -- (mod41) only for the folder check: joints rebuilt always re-detect (old joints are freed objects)
    if a == -1 and me.redetect_folder and addr(go) == (me.redetect_addr or 0) and now() < (me.redetect_t or 0) then a = me.go_addr end
    if a == -1 and me.redetect_folder then me.redetect_addr, me.redetect_t = addr(go), now() + 5 end
    me.redetect_folder = nil
    if a ~= me.go_addr then
        -- (mod41) the same player object read again (a view switch, a folder change): its scene is alive
        me.redetect_same = a == -1 and me.go ~= nil and addr(go) == me.go_addr
        forget_player()
        me.redetect_same = nil
        me.pc, me.go, me.go_addr = pc, go, addr(go)
        local ok_js, js = pcall(function() return go:call("get_Transform"):call("get_Joints") end)
        if not ok_js or js == nil then forget_player() return false end
        local jl = elements(js) -- (mod39) get_elements throws on the wrapped arrays: half-set player, no pose
        if jl == nil or #jl == 0 then forget_player() return false end
        me.joints = jl
        me.names = {}
        for i, j in ipairs(me.joints) do
            me.names[i] = j:call("get_Name")
            if me.names[i] == "root" then me.j_root = j end
            if me.names[i] == "Hip" then me.j_hip = j end
        end
        local folder = go:call("get_Folder")
        local path = folder and folder:call("get_Path") or ""
        local fchap = path:match("^MainGame/([^/]+)") or path
        me.chapter = me.charsel_chapter and me.charsel_chapter(fchap) or fchap
        if me.folders == nil or me.new_world then me.folders, me.new_world = {}, nil end -- (mod68) see ext.one_world
        if me.chapter ~= "" then me.folders[me.chapter] = true end
        local ok, kind = pcall(function() return pc:call("get_KindID"):call("ToString") end)
        me.kind = ok and kind or "?"
        if me.charsel_on_player then me.charsel_on_player(me) end
        me.appear_key = ""
        me.next_appear_check = 0
        me.weapon_blob, me.next_weapon_check = nil, 0
        me.player_sc = go:call("getComponent(System.Type)", TYPE_SOUND)
        me.sc_addr = me.player_sc and me.player_sc:get_address() or 0
        local ok_c, c = pcall(function() return go:call("get_Transform"):call("get_Child") end)
        c = ok_c and c or nil
        while c do
            local ok_cg, cgo = pcall(c.call, c, "get_GameObject")
            if ok_cg and cgo and cgo:call("get_Name") == "PlayerFlashLightController" then
                me.flashlight = cgo:call("getComponent(System.Type)", TYPE_FLASHLIGHT)
            end
            c = c:call("get_Next")
        end
        say("player %s in %s (%d joints)", me.kind, me.chapter, #me.joints)
        me.loaded_at, me.announce_load = now(), now() + 10
    end
    return true
end

-------------------------------------------------------------------------------------------------
-- wire format (string.pack, little endian)
-------------------------------------------------------------------------------------------------
local MSG_HELLO, MSG_APPEAR, MSG_POSE, MSG_PING, MSG_PONG, MSG_BYE, MSG_REQ_APPEAR, MSG_WEAPON = 1, 2, 3, 4, 5, 6, 7, 8
local MSG_SHOT, MSG_SOUND = 9, 10
local MSG_ENEMY, MSG_ENEMY_SKEL, MSG_REQ_ENEMY_SKEL, MSG_ENEMY_DAMAGE = 11, 12, 13, 14
local MSG_ENEMY_OWNERS, MSG_ENEMY_PRESENCE = 15, 16
local MSG_DOOR, MSG_ITEM_TAKEN = 17, 18
local MSG_GIMMICK, MSG_GIMMICK_FLAGS = 19, 20
local MSG_STORY = 21
local MSG = { BOX = 22, SAVE = 23, GIMMICK_TRIGGER = 24, REVIVE = 25, RESCUE = 26, RECIPES = 27,
    CUTSCENE = 28, LOADED = 29, STORY_FWD = 30, DROP = 31, DROP_TAKEN = 32, PLAY_REQ = 33, PLAY = 34, KIT = 35, WORLD = 36, CHECK_REQ = 37, CHECK = 38,
    BODY_SOUND = 39, DOOR_ANGLE = 41, GIM_JOINT = 42, SCENE = 43, CUT_PLAY = 44, ENEMIES_DEAD = 45, LOBBY = 46,
    NPC = 47, NPC_OWNERS = 48, KEY_GIVE = 49, FLOWS = 50, FIRE = 51, IMPACT = 52, AWAY = 53, ARMS = 54, GUNS = 55, BODY_STOP = 56, ELEVATOR = 57 }
local FLAG_CUTSCENE = 64
local FLAG_DOWN, FLAG_GRABBED = 128, 256
-- 512 (written as a number where used: the main chunk is at its 200 locals): off the ground, falling or
-- out of the world; nobody's game sends them to us then
local CH_CTRL, CH_POSE, CH_ENEMY = 0, 1, 2

local function q16(v)
    v = math.max(-1.0, math.min(1.0, v))
    return math.floor(v * 32767 + 0.5)
end

local function pack_quat(q, out)
    local s = q.w < 0 and -1 or 1 -- keep w >= 0 so the receiver can slerp the short way
    out[#out + 1] = q16(q.x * s); out[#out + 1] = q16(q.y * s)
    out[#out + 1] = q16(q.z * s); out[#out + 1] = q16(q.w * s)
end

local function unpack_quat(x, y, z, w)
    local q = Quaternion.new(w / 32767, x / 32767, y / 32767, z / 32767)
    return q:normalized()
end

local function msg_hello()
    return string.pack("<BBs2s2", MSG_HELLO, PROTO, VERSION, net and net.my_name() or "?")
end

local function msg_appear(a, names)
    local t = { string.pack("<Bs2s2B", MSG_APPEAR, a.kind, a.skel, #a.parts) }
    for _, p in ipairs(a.parts) do t[#t + 1] = string.pack("<s1s2s2", p.slot, p.mesh, p.mat) end
    t[#t + 1] = string.pack("<B", #names)
    for _, n in ipairs(names) do t[#t + 1] = string.pack("<s1", n) end
    return table.concat(t)
end

local function read_appear(data)
    local a = { parts = {}, names = {} }
    local _, n, pos
    _, a.kind, a.skel, n, pos = string.unpack("<Bs2s2B", data)
    for i = 1, n do
        local p = {}
        p.slot, p.mesh, p.mat, pos = string.unpack("<s1s2s2", data, pos)
        a.parts[i] = p
    end
    n, pos = string.unpack("<B", data, pos)
    for i = 1, n do a.names[i], pos = string.unpack("<s1", data, pos) end
    return a
end

local function local_flags()
    local f = 0
    local ok, common = pcall(function() return me.pc:call("get_Common") end)
    if ok and common then
        if common:call("get_IsCrouch") then f = f | 1 end
        if common:call("get_IsRun") then f = f | 2 end
        if common:call("get_IsHolding") then f = f | 4 end
        if common:call("get_IsShooting") then f = f | 8 end
    end
    if me.pc:call("get_IsFPSCharacter") then f = f | 16 end
    if in_cutscene and in_cutscene() then f = f | FLAG_CUTSCENE end
    if me.down then f = f | FLAG_DOWN end
    -- 1024: dead (on the game over screen until "Continue"): for the partner, as good as down
    if me.dead then f = f | 1024 end
    if me.grabbed then f = f | FLAG_GRABBED end
    if me.falling then f = f | 512 end -- off the ground
    local fc = me.flashlight
    if fc and fc:get_field("_IsLighting") and fc:get_field("_CurrentLightObject") and fc:get_field("_CurrentLight") then
        f = f | FLAG_FLASHLIGHT
    end
    return f
end

local seq = 0
local function msg_pose(t)
    local ok_tr, tr = pcall(me.go.call, me.go, "get_Transform")
    if not ok_tr or tr == nil then return nil end
    local pos = tr:call("get_Position")
    local rot = tr:call("get_Rotation")
    local ok_rp, rp = pcall(function() return me.j_root and me.j_root:call("get_LocalPosition") or nil end)
    local ok_hp, hp = pcall(function() return me.j_hip and me.j_hip:call("get_LocalPosition") or nil end)
    rp = (ok_rp and rp) or Vector3f.new(0, 0, 0)
    hp = (ok_hp and hp) or Vector3f.new(0, 0, 0)
    local v = {}
    pack_quat(rot, v)
    local head = string.pack("<BHds1fff hhhh ffffff HB", MSG_POSE, seq, t, me.chapter, pos.x, pos.y, pos.z,
        v[1], v[2], v[3], v[4], rp.x, rp.y, rp.z, hp.x, hp.y, hp.z, local_flags(), #me.joints)
    seq = (seq + 1) % 65536
    local q = {}
    for _, j in ipairs(me.joints) do pack_quat(j:call("get_LocalRotation"), q) end
    local msg = head .. string.pack("<" .. string.rep("h", #q), table.unpack(q))
    local hp = me.pc:call("get_HitPoint")
    msg = msg .. string.pack("<i4i4", hp and hp:call("get_CurrentHitPoint") or 0, hp and hp:call("get_CurrentMaximumHitPoint") or 0)
    -- flashlight: where the beam is relative to the body, and how it looks
    local fc = me.flashlight
    if fc and fc:get_field("_IsLighting") then
        local lgo = fc:get_field("_CurrentLightObject")
        local light = fc:get_field("_CurrentLight")
        if lgo and light then
            local lt = lgo:call("get_Transform")
            local inv = rot:inverse()
            local lp = inv * (lt:call("get_Position") - pos)
            local lq = {}
            pack_quat(inv * lt:call("get_Rotation"), lq)
            local cone, spread = 30, 10
            pcall(function() cone, spread = light:call("get_Cone"), light:call("get_Spread") end)
            msg = msg .. string.pack("<fffhhhhfff", lp.x, lp.y, lp.z, lq[1], lq[2], lq[3], lq[4],
                light:call("get_Intensity") or 1500, cone, spread)
        end
    end
    local okw, wb = pcall(me.weapon_bones, t)
    if okw and wb then msg = msg .. wb end
    return msg
end

local function read_pose(data)
    local s = {}
    local _, x, y, z, qx, qy, qz, qw, rx, ry, rz, hx, hy, hz, n, pos
    _, s.seq, s.t, s.chapter, x, y, z, qx, qy, qz, qw, rx, ry, rz, hx, hy, hz, s.flags, n, pos =
        string.unpack("<BHds1fff hhhh ffffff HB", data)
    s.pos = Vector3f.new(x, y, z)
    s.rot = unpack_quat(qx, qy, qz, qw)
    s.root = Vector3f.new(rx, ry, rz)
    s.hip = Vector3f.new(hx, hy, hz)
    s.j = {}
    for i = 1, n do
        qx, qy, qz, qw, pos = string.unpack("<hhhh", data, pos)
        s.j[i] = unpack_quat(qx, qy, qz, qw)
    end
    s.hp, s.hp_max, pos = string.unpack("<i4i4", data, pos)
    if s.flags & FLAG_FLASHLIGHT ~= 0 and #data >= pos + 31 then
        local cone, spread
        x, y, z, qx, qy, qz, qw, s.light_intensity, cone, spread, pos = string.unpack("<fffhhhhfff", data, pos)
        s.light_pos, s.light_rot = Vector3f.new(x, y, z), unpack_quat(qx, qy, qz, qw)
        s.light_cone, s.light_spread = cone, spread
    end
    -- the weapon's own bones that are off their rest pose (see me.weapon_bones)
    if #data >= pos + 14 and string.byte(data, pos) == 0x57 then
        local _, total, k
        _, total, k, x, y, z, pos = string.unpack("<BBBfff", data, pos)
        s.wb_total, s.wb, s.wpj = total, {}, Vector3f.new(x, y, z)
        for _ = 1, k do
            local i, px, py, pz
            i, px, py, pz, qx, qy, qz, qw, pos = string.unpack("<Bhhhhhhh", data, pos)
            s.wb[#s.wb + 1] = { i, Vector3f.new(px / 10000, py / 10000, pz / 10000), unpack_quat(qx, qy, qz, qw) }
        end
    end
    return s
end

-- The weapon's own bones (slide, trigger, hammer, magazine, cartridges: 4 to 26 of them): the copy's weapon
-- is a bare mesh with the same bones in their rest pose, so it didn't move when its owner shot or
-- reloaded. Each pose carries the bones that are off the pose they had when the weapon came into
-- the hand, and for 1 s after one goes back (a pose can be lost); index, position in 0.1 mm, rotation.
me.weapon_bones = function(t)
    local tr = me.weapon_tr
    if tr == nil or me.weapon_go_addr == 0 then return nil end
    local w = me.wb_state -- per weapon object: its bones, their rest pose, its parent joint (pj)
    if w == nil or w.addr ~= me.weapon_go_addr then
        local js = elements(tr:call("get_Joints")) or {}
        w = { addr = me.weapon_go_addr, joints = js, rest = {}, moved = {} }
        for i, j in ipairs(js) do
            local lp, lr = j:call("get_LocalPosition"), j:call("get_LocalRotation")
            w.rest[i] = { lp.x, lp.y, lp.z, lr.x, lr.y, lr.z, lr.w }
        end
        me.wb_state = w
    end
    local function i16(v)
        v = math.floor(v * 10000 + 0.5)
        return v > 32767 and 32767 or (v < -32767 and -32767 or v)
    end
    local parts = {}
    for i, j in ipairs(w.joints) do
        if i > 255 or #parts >= 64 then break end
        local lp, lr = j:call("get_LocalPosition"), j:call("get_LocalRotation")
        local r = w.rest[i]
        local sg = (lr.w * r[7] + lr.x * r[4] + lr.y * r[5] + lr.z * r[6]) < 0 and -1 or 1
        local off = math.abs(lp.x - r[1]) + math.abs(lp.y - r[2]) + math.abs(lp.z - r[3]) > 0.0005
            or math.abs(lr.x * sg - r[4]) + math.abs(lr.y * sg - r[5]) + math.abs(lr.z * sg - r[6]) + math.abs(lr.w * sg - r[7]) > 0.003
        if off then w.moved[i] = t end
        if off or t - (w.moved[i] or -10) < 1.0 then
            local q = {}
            pack_quat(lr, q)
            parts[#parts + 1] = string.pack("<Bhhhhhhh", i, i16(lp.x), i16(lp.y), i16(lp.z), q[1], q[2], q[3], q[4])
        end
    end
    -- the joint it hangs on changes with the same weapon (holster -> hand)
    local okp, pjn = pcall(tr.call, tr, "get_ParentJoint")
    pjn = okp and pjn or ""
    if w.pj_name ~= pjn then
        w.pj_name = pjn
        w.pj = (pjn ~= "" and me.go:call("get_Transform"):call("getJointByName", pjn)) or false
    end
    local wp = w.pj and w.pj:call("get_LocalPosition") or Vector3f.new(0, 0, 0)
    return string.pack("<BBBfff", 0x57, math.min(#w.joints, 255), #parts, wp.x, wp.y, wp.z) .. table.concat(parts)
end

-------------------------------------------------------------------------------------------------
-- puppet: the partner's body in our world
-------------------------------------------------------------------------------------------------
local Puppet = {}
Puppet.__index = Puppet

-- "Character/ch/ch02/0200/01/00/ch0200_01_00.mesh" -> part prefab candidates in "Character/ch/ch02/0200/01/"
-- Every path tried that doesn't exist shows as "[Missing file]" on screen (REFramework), so the one
-- that exists comes first: _000 for almost every part (the mesh is set from the partner's anyway), the
-- known first prefab for the parts without one (from the game's file list), and a path found missing
-- is never tried again.
Puppet.PFB_FIRST = { ["0100/08"] = "005", ["0100/41"] = "001", ["0100/44"] = "001", ["0150/08"] = "005",
    ["0150/09"] = "004", ["0151/08"] = "005", ["0152/08"] = "005", ["0153/08"] = "005", ["0153/09"] = "004",
    ["0200/15"] = "005", ["0200/45"] = "001", ["0200/48"] = "014" }
Puppet.pfb_missing = {}
local function prefab_candidates(mesh)
    local dir, model, slot, var = mesh:match("^(.-/)(%d%d%d%d)/(%d%d)/(%d%d)/[^/]+%.mesh$")
    if not dir then return {} end
    local base = dir .. model .. "/" .. slot .. "/ch" .. model .. "_" .. slot .. "_"
    local first = Puppet.PFB_FIRST[model .. "/" .. slot]
    local c, seen = {}, {}
    local function add(p) if not seen[p] and not Puppet.pfb_missing[p:lower()] then seen[p] = true c[#c + 1] = p end end
    if first then add(base .. first .. ".pfb") end
    add(base .. "000.pfb")
    add(base .. var .. "0.pfb")
    for i = 1, 12 do add(base .. string.format("%03d", i) .. ".pfb") end
    return c
end

function Puppet.new(name, appear)
    local p = setmetatable({ name = name, appear = appear, state = "loading", loads = {}, parts = {},
        root = nil, jmap = nil, j_root = nil, j_hip = nil, t0 = now(), visible = true }, Puppet)
    for _, part in ipairs(appear.parts) do
        for _, path in ipairs(prefab_candidates(part.mesh)) do
            if prefab_exists(path) then
                local pf = load_prefab(path)
                if pf then p.loads[#p.loads + 1] = { part = part, pf = pf, path = path } end
                break
            end
            Puppet.pfb_missing[path:lower()] = true
        end
    end
    p.skel = resource_holder("via.motion.SkeletonResource", "via.motion.SkeletonResourceHolder", appear.skel)
    if p.skel == nil or #p.loads == 0 then
        p.state = "failed"
        say("can't build %s's character (skeleton %s, %d parts found)", name, appear.skel, #p.loads)
    end
    return p
end

local function set_part_look(go, part)
    local mesh = go:call("getComponent(System.Type)", TYPE_MESH)
    if mesh == nil then return end
    local cur = mesh:call("getMesh")
    if cur and cur:call("get_ResourcePath") == part.mesh then return end
    local mh = resource_holder("via.render.MeshResource", "via.render.MeshResourceHolder", part.mesh)
    local mm = part.mat ~= "" and resource_holder("via.render.MeshMaterialResource", "via.render.MeshMaterialResourceHolder", part.mat)
    if mh then mesh:call("setMesh", mh) end
    if mm then mesh:call("set_Material", mm) end
end

function Puppet:build_step()
    if self.state ~= "loading" then return end
    for _, l in ipairs(self.loads) do
        if not l.pf:call("get_Ready") then
            if now() - self.t0 < 15 then return end
            say("part %s didn't load, skipped", l.path)
            l.skip = true
        end
    end
    local root = M_GO_CREATE:call(nil, "re9coop_" .. self.name)
    if root == nil then self.state = "failed" return end
    self.root = root:add_ref()
    local ds = root:call("createComponent(System.Type)", TYPE_DUMMYSKEL)
    ds:call("set_SkeletonResourceHandle", self.skel)
    local rtr = root:call("get_Transform")
    local origin = Vector3f.new(0, -1000, 0) -- out of sight until the first pose arrives
    rtr:call("set_Position", origin)
    for _, l in ipairs(self.loads) do
        if not l.skip then
            local go = l.pf:call("instantiate(via.vec3)", origin)
            if go then
                go = go:add_ref()
                local t = go:call("get_Transform")
                t:call("setParent(via.Transform, System.Boolean)", rtr, false)
                t:call("set_LocalPosition", Vector3f.new(0, 0, 0))
                t:call("set_LocalRotation", Quaternion.new(1, 0, 0, 0))
                set_part_look(go, l.part)
                self.parts[#self.parts + 1] = go
            end
        end
    end
    self.loads = {}
    pcall(Puppet.bind_strands, self)
    local by_name = {}
    local js = rtr:call("get_Joints")
    for _, j in ipairs(elements(js) or {}) do by_name[j:call("get_Name")] = j end
    self.jmap = {}
    for i, n in ipairs(self.appear.names) do self.jmap[i] = by_name[n] or false end
    self.j_root, self.j_hip = by_name["root"], by_name["Hip"]
    self.jnames = by_name -- joint name -> joint (the weapon's parent joint is looked up here)
    self.state = "ready"
    say("%s's character is ready (%d parts)", self.name, #self.parts)
end

-- Strand hair (Leon's, Grace's): a child "..._Strand_Hair" of the hair part whose GpuStrandsDynamics the
-- game's costume system binds to the part named by its MontageStrandsDynamicsBinder ("10", the face). A
-- puppet has no costume system: its strands stayed unbound, blew up (bounds of 100 km) and the partner
-- looked bald. They are bound here to the puppet's own part, and reset once the puppet stands where it
-- is (the first pose, a teleport), or they would trail from where it was.
Puppet.STRANDS = { dyn = sdk.typeof("via.dynamics.GpuStrandsDynamics"), binder = sdk.typeof("app.MontageStrandsDynamicsBinder"),
    ref = sdk.find_type_definition("via.GameObjectRef") }

function Puppet:bind_strands()
    local T = Puppet.STRANDS
    local by_slot = {}
    for _, go in ipairs(self.parts) do
        local slot = go:call("get_Name"):match("^ch%d%d%d%d_(%d%d)_")
        if slot then by_slot[slot] = go end
    end
    self.strands = {}
    for _, go in ipairs(self.parts) do
        local c = go:call("get_Transform"):call("get_Child")
        while c do
            local g = c:call("get_GameObject")
            local d = g and g:call("getComponent(System.Type)", T.dyn)
            local b = d and g:call("getComponent(System.Type)", T.binder)
            local target = b and by_slot[b:call("get_BindTargetName")]
            if target then
                local ref = ValueType.new(T.ref)
                ref:call(".ctor(via.GameObject)", target)
                d:call("set_BindingGameObject", ref)
                self.strands[#self.strands + 1] = d
            end
            c = c:call("get_Next")
        end
    end
end

function Puppet:apply(pos, rot, s_a, s_b, f)
    local rtr = self.root:call("get_Transform")
    rtr:call("set_Position", pos)
    rtr:call("set_Rotation", rot)
    if self.strands and #self.strands > 0 then
        if self.strand_pos == nil or (pos - self.strand_pos):length() > 3 then self.strand_reset = 2 end
        self.strand_pos = pos
        if self.strand_reset then
            -- two frames later: the joints have taken the new pose by then
            self.strand_reset = self.strand_reset - 1
            if self.strand_reset <= 0 then
                self.strand_reset = nil
                for _, d in ipairs(self.strands) do pcall(d.call, d, "ResetSimulation") end
            end
        end
    end
    local ja, jb = s_a.j, s_b.j
    for i, j in ipairs(self.jmap) do
        if j and ja[i] then
            j:call("set_LocalRotation", (jb[i] and f > 0) and ja[i]:slerp(jb[i], f) or ja[i])
        end
    end
    if self.j_root then self.j_root:call("set_LocalPosition", s_a.root + (s_b.root - s_a.root) * f) end
    if self.j_hip then self.j_hip:call("set_LocalPosition", s_a.hip + (s_b.hip - s_a.hip) * f) end
end

local rig_enable -- below, with the lights

function Puppet:set_visible(v)
    if self.state ~= "ready" or self.visible == v then return end
    self.visible = v
    if not v and me.silence then pcall(me.silence, self) end -- (mod66)
    self.root:call("set_DrawSelf", v)
    for _, go in ipairs(self.parts) do go:call("set_DrawSelf", v) end
    if self.weapon then self.weapon:call("set_DrawSelf", v and self.weapon_mesh ~= "") end
    if not v and self.torch and self.torch_on then
        rig_enable(self.torch, false, false, false)
        self.torch_on = false
    end
end

-- A bare mesh on the weapon's hand joint with its exact local position and rotation.
function Puppet:set_weapon(w, mat_legacy)
    local mesh_path, mat_path, pj, px, py, pz, rw, rx, ry, rz
    if type(w) == "table" then
        mesh_path, mat_path = w.mesh or "", w.mat or ""
        pj = w.pj or "R_Wep"
        px, py, pz = w.px or 0, w.py or 0, w.pz or 0
        rw, rx, ry, rz = w.rw or 1, w.rx or 0, w.ry or 0, w.rz or 0
    else
        mesh_path, mat_path = w or "", mat_legacy or ""
        pj, px, py, pz, rw, rx, ry, rz = "R_Wep", 0, 0, 0, 1, 0, 0, 0
    end
    -- the joint the weapon hangs on there, by name (up to v0.17.0 this looked in jmap, a list by
    -- number, so every weapon went to R_Wep with the offset it had from its own joint: a hatchet on the
    -- hip chain or a pistol coming out of the holster stuck out of the hand at an odd angle, or sat inside
    -- the body where nobody saw it). A joint we don't have: the hand, as it lies in a hand.
    local want_pj = "R_Wep"
    if pj ~= "" and self.jnames and self.jnames[pj] then
        want_pj = pj
    elseif pj ~= "R_Wep" then
        px, py, pz, rw, rx, ry, rz = 0, 0, 0, 1, 0, 0, 0
    end
    local wkey = string.format("%s|%s|%s|%.3f,%.3f,%.3f|%.3f,%.3f,%.3f,%.3f",
        mesh_path, mat_path, want_pj, px, py, pz, rw, rx, ry, rz)
    if self.state ~= "ready" or self.weapon_key == wkey then return end
    local same_res = self.weapon_mesh == mesh_path and self.weapon_mat == mat_path
    self.weapon_mesh, self.weapon_mat, self.weapon_key = mesh_path, mat_path, wkey
    if self.weapon == nil then
        local go = M_GO_CREATE:call(nil, "re9coop_" .. self.name .. "_weapon")
        if go == nil then return end
        self.weapon = go:add_ref()
        self.weapon_meshc = go:call("createComponent(System.Type)", TYPE_MESH)
        go:call("get_Transform"):call("setParent(via.Transform, System.Boolean)", self.root:call("get_Transform"), false)
        self.weapon_pj = nil
    end
    local t = self.weapon:call("get_Transform")
    if self.weapon_pj ~= want_pj then
        self.weapon_pj = want_pj
        t:call("set_ParentJoint", want_pj)
    end
    t:call("set_LocalPosition", Vector3f.new(px, py, pz))
    t:call("set_LocalRotation", Quaternion.new(rw, rx, ry, rz))
    if not same_res and mesh_path ~= "" then
        -- our own copy of the same weapon, loaded already, if we carry it (a holder made while the host's
        -- world was loading never loaded: the guest's copy of the host held nothing, 2026-12-09)
        local mh, mm
        pcall(function()
            local c = me.go and me.go:call("get_Transform"):call("get_Child")
            while c do
                local m = c:call("get_GameObject"):call("getComponent(System.Type)", TYPE_MESH)
                local h = m and m:call("getMesh")
                if h and h:call("get_ResourcePath") == mesh_path then
                    mh = h
                    local mt = m:call("get_Material")
                    if mt and mt:call("get_ResourcePath") == mat_path then mm = mt end
                    break
                end
                c = c:call("get_Next")
            end
        end)
        mh = mh or resource_holder("via.render.MeshResource", "via.render.MeshResourceHolder", mesh_path)
        mm = mm or (mat_path ~= "" and resource_holder("via.render.MeshMaterialResource", "via.render.MeshMaterialResourceHolder", mat_path))
        if mh then self.weapon_meshc:call("setMesh", mh) end
        if mm then self.weapon_meshc:call("set_Material", mm) end
    end
    self.weapon:call("set_DrawSelf", self.visible and mesh_path ~= "")
    self.weapon_check = not same_res and mesh_path ~= "" and now() + 5 or self.weapon_check
end

-- (mod48) A weapon whose model this game doesn't have (wp0117: "Missing file", 2026-12-22): 5 s later the
-- copy's mesh still has no materials. It holds the model of our own weapon instead of nothing.
function Puppet:weapon_fallback(t_now)
    if self.weapon_check == nil or t_now < self.weapon_check or self.weapon_meshc == nil then return end
    self.weapon_check = nil
    local ok, n = pcall(self.weapon_meshc.call, self.weapon_meshc, "get_MaterialNum")
    if not ok or type(n) ~= "number" or n > 0 then return end
    local c = me.go and me.go:call("get_Transform"):call("get_Child")
    while c do
        local go = c:call("get_GameObject")
        local m = (go:call("get_Name") or ""):match("^arm") and go:call("getComponent(System.Type)", TYPE_MESH)
        local h = m and m:call("getMesh")
        if h and (h:call("get_ResourcePath") or "") ~= "" and h:call("get_ResourcePath") ~= self.weapon_mesh then
            self.weapon_meshc:call("setMesh", h)
            local mt = m:call("get_Material")
            if mt then self.weapon_meshc:call("set_Material", mt) end
            say("%s's weapon model isn't in this game (%s): showing one of yours", tostring(self.name), tostring(self.weapon_mesh))
            return
        end
        c = c:call("get_Next")
    end
end

-- The partner's weapon bones (from me.weapon_bones) on our copy of the weapon; the ones they stop
-- sending go back to the copy's rest pose. Only when the copy's weapon has as many bones as theirs.
function Puppet:set_weapon_bones(s)
    if self.state ~= "ready" or self.weapon == nil or self.weapon_mesh == "" then return end
    -- where the weapon's joint (R_Wep) sits in the hand: the animation moves it (8 cm for the pistol) and
    -- the pose only carries rotations, so the copy's weapon sat deep in the palm
    local pj = self.weapon_pj and self.jnames and self.jnames[self.weapon_pj]
    if self.wpj_joint and self.wpj_joint ~= pj then
        pcall(self.wpj_joint.call, self.wpj_joint, "set_LocalPosition", self.wpj_rest)
        self.wpj_joint = nil
    end
    if pj and s and s.wpj then
        if self.wpj_joint == nil then self.wpj_joint, self.wpj_rest = pj, pj:call("get_LocalPosition") end
        pj:call("set_LocalPosition", s.wpj)
    end
    if self.wj_mesh ~= self.weapon_mesh then
        -- (modified build) the old mesh's joints are gone with it (setMesh rebuilt them, or the weapon was
        -- made again): forgotten, nothing written into them
        self.wj, self.wj_rest, self.wj_set = nil, nil, nil
        local js = elements(self.weapon:call("get_Transform"):call("get_Joints")) or {}
        if #js == 0 then
            -- the mesh is still loading; one that hasn't in 2 s never will: the weapon is made again
            -- (up to 3 times a weapon)
            local t = now()
            if self.wj_wait_mesh ~= self.weapon_mesh then self.wj_wait_mesh, self.wj_wait_t, self.wj_remakes = self.weapon_mesh, t, 0 end
            if self.visible and t - self.wj_wait_t > 2 and self.wj_remakes < 3 then
                self.wj_remakes, self.wj_wait_t = self.wj_remakes + 1, t
                destroy_go(self.weapon)
                self.weapon, self.weapon_meshc, self.weapon_key, self.weapon_mesh, self.weapon_mat = nil, nil, nil, nil, nil
                self.wpj_joint = nil
            end
            return
        end
        self.wj_mesh, self.wj, self.wj_rest, self.wj_set = self.weapon_mesh, js, {}, {}
        for i, j in ipairs(js) do self.wj_rest[i] = { j:call("get_LocalPosition"), j:call("get_LocalRotation") } end
    end
    local wb = s and s.wb
    if wb and s.wb_total ~= #self.wj then wb = nil end
    local seen = {}
    for _, e in ipairs(wb or {}) do
        local j = self.wj[e[1]]
        if j then
            j:call("set_LocalPosition", e[2])
            j:call("set_LocalRotation", e[3])
            seen[e[1]], self.wj_set[e[1]] = true, true
        end
    end
    for i in pairs(self.wj_set) do
        if not seen[i] then
            local j, r = self.wj[i], self.wj_rest[i]
            if j and r then
                j:call("set_LocalPosition", r[1])
                j:call("set_LocalRotation", r[2])
            end
            self.wj_set[i] = nil
        end
    end
end

-- Lights: a light component made with createComponent() ignores its intensity / cone / spread (they
-- read back 0), so the puppet's lights come from the game's own flashlight pool prefab (a configured
-- SpotLight with a PointLight, light shaft and lens flare under it). One copy is the flashlight, one
-- the muzzle flash.
local LIGHT_RIG_PFB = "AppSystem/Character/CharacterPrefab/PlayerCommon/Prefab/PlayerFlashLightPoolObject.pfb"

local function light_rig(at)
    local pf = load_prefab(LIGHT_RIG_PFB)
    if pf == nil or not pf:call("get_Ready") then return nil end
    local go = pf:call("instantiate(via.vec3)", at)
    if go == nil then return nil end
    local rig = { go = go:add_ref(), spot = go:call("getComponent(System.Type)", TYPE_SPOTLIGHT) }
    local c = go:call("get_Transform"):call("get_Child")
    while c do
        local cgo = c:call("get_GameObject")
        local n = cgo:call("get_Name")
        if n == "PointLight" then rig.point = cgo:call("getComponent(System.Type)", TYPE_POINTLIGHT) end
        if n == "LightShaft" then rig.shaft = cgo:call("getComponent(System.Type)", TYPE_LIGHTSHAFT) end
        if n == "LensFlare" then rig.flare = cgo:call("getComponent(System.Type)", TYPE_LENSFLARE) end
        c = c:call("get_Next")
    end
    return rig
end

rig_enable = function(rig, spot, point, extras)
    if rig == nil then return end
    if rig.spot then rig.spot:call("set_Enabled", spot) end
    if rig.point then rig.point:call("set_Enabled", point) end
    if rig.shaft then pcall(rig.shaft.call, rig.shaft, "set_Enabled", extras) end
    if rig.flare then pcall(rig.flare.call, rig.flare, "set_Enabled", extras) end
end

-- Muzzle flash: a short burst of warm point light at the gun. The game's own muzzle-flash effect
-- can't be used here (handing it the puppet's bare gun object crashed the game).
function Puppet:flash(t_now, muzzle)
    if self.state ~= "ready" or not self.visible then return end
    local at = muzzle or self:hand_position()
    if at == nil then return end
    if self.muzzle == nil then
        self.muzzle = light_rig(at)
        if self.muzzle == nil then return end
        rig_enable(self.muzzle, false, false, false)
        if self.muzzle.point then
            self.muzzle.point:call("set_Color", Vector3f.new(1.0, 0.72, 0.38))
            self.muzzle.point:call("set_ShadowEnable", false)
        end
    end
    if self.muzzle.point == nil then return end
    self.muzzle.go:call("get_Transform"):call("set_Position", at)
    self.muzzle.point:call("set_Radius", cfg.flash_radius + 0.0)
    self.muzzle.point:call("set_Intensity", cfg.flash_power + 0.0)
    self.muzzle.point:call("set_Enabled", true)
    self.flash_until = t_now + 0.06
end

-- (mod63) How bright the partner's flashlight is drawn (of its real brightness), and whether it points at us: it
-- blinded whoever it pointed at. axis: the light's axis; fwd: their body's front (tells which way along the axis the
-- beam goes); from: the light; eye: our head.
Puppet.torch_glare = function(axis, fwd, from, eye)
    local level = math.max(0, math.min(1, tonumber(cfg.torch_level) or 0.5))
    if eye == nil then return level, false end
    local to = eye - from
    local d = to:length()
    if d < 0.01 then return level * 0.1, true end
    local side = axis.x * fwd.x + axis.y * fwd.y + axis.z * fwd.z < 0 and -1 or 1
    local dot = side * (axis.x * to.x + axis.y * to.y + axis.z * to.z) / d
    -- full to the side (60 degrees off or more), a tenth straight at us; past 25 m it no longer matters
    local at_us = math.max(0, math.min(1, (dot - 0.5) / 0.4)) * math.max(0, math.min(1, (25 - d) / 10))
    return level * (1 - 0.9 * at_us), at_us > 0
end

-- The partner's flashlight, placed where theirs is relative to their body.
function Puppet:update_flashlight(snap, pos, rot)
    local on = snap ~= nil and snap.light_pos ~= nil and self.visible
    if not on then
        if self.torch and self.torch_on then
            rig_enable(self.torch, false, false, false)
            self.torch_on = false
        end
        return
    end
    if self.torch == nil then
        self.torch = light_rig(pos)
        if self.torch == nil then return end
    end
    local t = self.torch.go:call("get_Transform")
    t:call("set_Position", pos + rot * snap.light_pos)
    t:call("set_Rotation", rot * snap.light_rot)
    local spot = self.torch.spot
    -- (mod63) no lens flare at all (a white screen from the front), the visible beam only when it isn't at us
    local okg, level, at_us = pcall(function()
        local eye = me.go and me.go:call("get_Transform"):call("get_Position") + Vector3f.new(0, 1.5, 0) or nil
        return Puppet.torch_glare(t:call("get_AxisZ"), rot * Vector3f.new(0, 0, 1), t:call("get_Position"), eye)
    end)
    if not okg then level, at_us = 0.3, true end
    -- eased, so that it doesn't flicker as they look around
    self.torch_level = (self.torch_level or level) + (level - (self.torch_level or level)) * 0.2
    local shaft = not at_us and level > 0
    if spot then
        spot:call("set_Intensity", snap.light_intensity * self.torch_level + 0.0)
        spot:call("set_Cone", snap.light_cone + 0.0)
        spot:call("set_Spread", snap.light_spread + 0.0)
    end
    if not self.torch_on then
        rig_enable(self.torch, true, false, false) -- (mod63) nor its fill light: it lit us up close
        self.torch_on, self.torch_shaft = true, false
    end
    if self.torch.shaft and self.torch_shaft ~= shaft then
        self.torch_shaft = shaft
        pcall(self.torch.shaft.call, self.torch.shaft, "set_Enabled", shaft)
    end
end

function Puppet:update_fx(t_now)
    if self.flash_until and t_now >= self.flash_until then
        self.flash_until = nil
        if self.muzzle and self.muzzle.point then self.muzzle.point:call("set_Enabled", false) end
    end
end

function Puppet:hand_position()
    if self.state ~= "ready" then return nil end
    local j = self.root:call("get_Transform"):call("getJointByName", "R_Wep")
    return j and j:call("get_Position") or nil
end

function Puppet:head_position()
    if self.state ~= "ready" then return nil end
    local t = self.root:call("get_Transform")
    local j = t:call("getJointByName", "Head_0") or t:call("getJointByName", "Head")
    return j and j:call("get_Position") or nil
end

function Puppet:destroy()
    if me.silence then pcall(me.silence, self) end -- (mod66) before its GameObject goes
    self.jmap, self.j_root, self.j_hip, self.weapon_meshc, self.jnames = nil, nil, nil, nil, nil
    self.wj, self.wj_rest, self.wj_set, self.wj_mesh = nil, nil, nil, nil
    if self.muzzle then destroy_go(self.muzzle.go) end
    if self.torch then destroy_go(self.torch.go) end
    self.muzzle, self.torch, self.torch_on = nil, nil, false
    destroy_go(self.weapon)
    for _, go in ipairs(self.parts) do destroy_go(go) end
    destroy_go(self.root)
    self.parts, self.root, self.weapon, self.state = {}, nil, nil, "gone"
end

-------------------------------------------------------------------------------------------------
-- remote peers
-------------------------------------------------------------------------------------------------
local LOOPBACK_ID = "1"
local peers = {}          -- steam id string -> peer
local enemy_ctrl, enemy_recv, enemies_reset -- set in the "shared enemies" section
local world_ctrl, world_reset -- set in the "shared doors and pickups" section
local gimmick_ctrl, gimmick_reset -- set in the "shared gimmick states" section
local story_ctrl, story_reset, go_to_partner_chapter -- set in the "story" section
-- Functions set by the later sections (item box, saves, downed / grabbed), and the jobs that must run
-- inside the game's GUI update: everything that changes the game's world (scene jumps, story steps,
-- doors, pickups, saves, inventories). Done from REFramework's frame callbacks, such changes crashed
-- the game a moment later on one of its worker threads (heap corruption, mostly in its lock-on scan).
local ext = { jobs = {} }
-- (mod61: was 1024, and what didn't fit was lost without a word: story steps, doors and pickups wait here during a load)
ext.later = function(fn)
    if #ext.jobs < 16384 then ext.jobs[#ext.jobs + 1] = fn else ext.fault("too much waiting for the game", "a change was dropped") end
end
-- (mod61) An error: said once, then at most once a minute with how many there were, and written to the debug log. One
-- that came every frame pushed all the rest out of both logs.
ext.faults = {}
ext.fault = function(what, err)
    local key = what .. tostring(err)
    local e, t = ext.faults[key], os.clock()
    if e == nil then
        e = { n = 0, t = -100 }
        ext.faults[key] = e
    end
    e.n = e.n + 1
    if t - e.t < 60 then return end
    e.t = t
    say("%s: %s%s", what, tostring(err), e.n > 1 and string.format(" (%d times)", e.n) or "")
    if ext.dbg then pcall(ext.dbg, "ERROR %s: %s (%d)", what, tostring(err), e.n) end
end
ext.try = function(what, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then ext.fault(what, err) end
    return ok
end

-- (modified build) diagnostic log: what the door and enemy sync did and why, the last 600 lines, written
-- to reframework/data/re9coop_debug.log every 5 s (cfg.debug_log). Send it along with a bug report.
ext.dbg_lines, ext.dbg_flush_t = {}, 0
-- (mod46) the last run's log is kept: a restart after getting stuck wrote over what showed why
pcall(function()
    local old = fs.read("re9coop_debug.log")
    if type(old) == "string" and #old > 0 then fs.write("re9coop_debug.prev.log", old) end
end)
ext.dbg = function(fmt, ...)
    if not cfg.debug_log then return end
    local ok, msg = pcall(string.format, fmt, ...)
    local l = ext.dbg_lines
    l[#l + 1] = string.format("%s %.2f %s %s", os.date("%H:%M:%S"), os.clock(), me.chapter or "", ok and msg or fmt)
    ext.dbg_dirty = true -- (mod42)
    if #l > 800 then table.move(l, #l - 599, #l, 1) for i = #l, 601, -1 do l[i] = nil end end
end
ext.dbg_flush = function()
    if not cfg.debug_log or os.clock() < ext.dbg_flush_t then return end
    ext.dbg_flush_t = os.clock() + 5
    if #ext.dbg_lines == 0 or not ext.dbg_dirty then return end
    ext.dbg_dirty = false
    pcall(fs.write, "re9coop_debug.log", table.concat(ext.dbg_lines, "\n") .. "\n")
end
re.on_frame(function() pcall(ext.dbg_flush) end)
local loopback = false
local stats = { tx = 0, rx = 0, tx_bytes = 0, rx_bytes = 0, rate_t = 0, tx_kbps = 0, rx_kbps = 0 }

local function peer(id)
    local p = peers[id]
    if p == nil then
        p = { id = id, name = id == LOOPBACK_ID and "Echo (you)" or "?", proto = 0, appear = nil, puppet = nil,
              snaps = {}, off = nil, last = 0, rtt = nil, chapter = "", asked = 0 }
        peers[id] = p
    end
    return p
end

local function drop_peer(id)
    local p = peers[id]
    if p == nil then return end
    if p.puppet then p.puppet:destroy() end
    peers[id] = nil
    if ext.on_peer_left then pcall(ext.on_peer_left, id) end
    say("%s left", p.name)
end

-------------------------------------------------------------------------------------------------
-- shots and gun sounds
-------------------------------------------------------------------------------------------------
local fx_out = {}          -- our own shots / gun sounds caught by the hooks, sent from tick_send
local fx_replaying = false -- true while we play a partner's sound, so our own hook ignores it

-- One muzzle flash per shot of our equipped gun.
-- (mod40) our weapon: the equipped one, or any arm* object of our player and its children (me.gun_set,
-- refreshed every second). Matched against the one object read_weapon picks, a gun whose shots come from
-- another of its parts (machine guns, first person) sent none: the partner didn't hear them.
me.is_gun = function(a)
    return a ~= 0 and (a == me.weapon_go_addr or (me.gun_set ~= nil and me.gun_set[a] == true))
end
me.refresh_gun_set = function()
    local set, guns = {}, {}
    pcall(function()
        local c = me.go:call("get_Transform"):call("get_Child")
        while c do
            local cgo = c:call("get_GameObject")
            if (cgo:call("get_Name") or ""):match("^arm") then
                set[cgo:get_address()] = true
                local g = cgo:call("getComponent(System.Type)", me.T_GUN)
                if g then guns[cgo:call("get_Name")] = { gun = g, go = cgo } end
                local cc = c:call("get_Child")
                while cc do
                    set[cc:call("get_GameObject"):get_address()] = true
                    cc = cc:call("get_Next")
                end
            end
            c = c:call("get_Next")
        end
    end)
    me.gun_set, me.guns = set, guns
end
me.T_GUN = sdk.typeof("app.Gun")

sdk.hook(M_MUZZLE, function(args)
    if #fx_out >= 32 then return end
    local this = sdk.to_managed_object(args[2])
    local go = this and this:call("get_GameObject")
    if go and me.is_gun(go:get_address()) then
        fx_out[#fx_out + 1] = string.pack("<B", MSG_SHOT)
        -- (mod40) our gun's shot sound: the gun sound right around the flash (a fallback for the partner's)
        local t = os.clock()
        local ls = me.last_gun_snd
        if ls and t - ls.t < 0.1 then me.last_gun = { sc = ls.sc, id = ls.id, go_addr = me.go_addr, gun = ls.gun } else me.want_shot_snd = t end
    end
end, nil)

-- Every sound our gun makes (shot, tail, mechanics, raise / lower, empty click): the first
-- GameObject argument is the gun. Compared as raw pointers: this runs for every sound in the game.
sdk.hook(M_SND_FULL, function(args)
    if fx_replaying then return end
    if ext.gunfx.is_shot(args) or #fx_out >= 32 then return end
    if me.is_gun(sdk.to_int64(args[4])) then
        local id = sdk.to_int64(args[3]) & 0xFFFFFFFF
        fx_out[#fx_out + 1] = string.pack("<BI4", MSG_SOUND, id)
        local t = os.clock()
        if me.want_shot_snd and t - me.want_shot_snd < 0.1 then
            me.want_shot_snd = nil
            me.last_gun = { sc = sdk.to_managed_object(args[2]), id = id, go_addr = me.go_addr, gun = sdk.to_int64(args[4]) }
        else
            me.last_gun_snd = me.last_gun_snd or {}
            me.last_gun_snd.t, me.last_gun_snd.id = t, id
            me.last_gun_snd.sc = sdk.to_managed_object(args[2])
            me.last_gun_snd.gun = sdk.to_int64(args[4])
        end
    end
end, nil)

-- The sounds of our body: footsteps (on whatever floor is underfoot), clothes, breathing, hands. Our
-- player's own sound container starts them with our player as the source object; they're caught as
-- they start (every sound in the game passes here: the container is compared first, as a raw pointer).
sdk.hook(sdk.find_type_definition("soundlib.SoundContainer"):get_method(
    "onPostRequestInfoStart(soundlib.SoundManager.RequestInfo)"), function(args)
    if me.sc_addr == 0 or sdk.to_int64(args[2]) ~= me.sc_addr or #fx_out >= 32 or not cfg.body_sounds then return end
    local ri = sdk.to_managed_object(args[3])
    local src = ri and ri:get_field("<SrcGameObj>k__BackingField")
    if src == nil or src:get_address() ~= me.go_addr then return end
    local id = ri:get_field("_TriggerId")
    local sh = me.shot
    if id and sh and sh.id == id & 0xFFFFFFFF and os.clock() - sh.t < 0.4 then me.shot_kind = 1 return end -- (mod57)
    if id then
        id = id & 0xFFFFFFFF
        me.body_sent[id] = true
        fx_out[#fx_out + 1] = string.pack("<BI4", MSG.BODY_SOUND, id)
    end
end, nil)

-- (mod66) Sounds that go on until they're told to stop (breathing, moaning when hurt). Since mod2 the partner's
-- body sounds were played at a point in the world, attached to nothing: the game's stop goes by the object the
-- sound was started on, so it never reached them and the partner's Leon moaned for good. They're attached to
-- the copy again; our game's own stops are sent as well; and all of a copy's sounds are stopped before it's
-- destroyed or hidden (what the detached sounds were for: none may follow a freed object).
me.body_sent = {} -- the body sounds sent and not stopped since
me.stop_m = nil   -- stopTriggered(trigger, source object, ...): { m = method, types = its parameters }
do
    local plain = { ["System.UInt32"] = 0, ["System.Int32"] = 0, ["System.Single"] = 0.0, ["System.Boolean"] = false }
    local seen = {}
    for _, m in ipairs(sdk.find_type_definition("soundlib.SoundContainer"):get_methods()) do
        local name = m:get_name()
        if name == "stopTriggered" or name == "stopAll" then
            pcall(function()
                local types = {}
                for i, pt in ipairs(m:get_param_types()) do types[i] = pt:get_full_name() end
                seen[#seen + 1] = name .. "(" .. table.concat(types, ", ") .. ")"
                local by_id = name == "stopTriggered"
                if by_id and types[1] ~= "System.UInt32" then return end
                if by_id and types[2] == "via.GameObject" then
                    local ok = true
                    for i = 3, #types do ok = ok and (plain[types[i]] ~= nil or types[i] == "via.GameObject") end
                    if ok and (me.stop_m == nil or #types < #me.stop_m.types) then me.stop_m = { m = m, types = types } end
                end
                local go_arg = by_id and types[2] == "via.GameObject" and 4 or not by_id and types[1] == "via.GameObject" and 3 or nil
                sdk.hook(m, function(args)
                    if fx_replaying or me.sc_addr == 0 or sdk.to_int64(args[2]) ~= me.sc_addr or next(me.body_sent) == nil then return end
                    local src = go_arg and sdk.to_int64(args[go_arg]) or 0
                    if src ~= 0 and src ~= me.go_addr then return end
                    local id = by_id and (sdk.to_int64(args[3]) & 0xFFFFFFFF) or 0
                    if by_id and not me.body_sent[id] then return end
                    if by_id then me.body_sent[id] = nil else me.body_sent = {} end
                    fx_out[#fx_out + 1] = string.pack("<BI4", MSG.BODY_STOP, id) -- (never dropped for a full list)
                end, nil)
            end)
        end
    end
    log.info(TAG .. "sound stops: " .. table.concat(seen, "; ") .. (me.stop_m and "" or " (none usable for one object)"))
    me.stop_one = function(pup, id)
        local s = me.stop_m
        if s == nil then return end
        local a = {}
        for i = 3, #s.types do a[i - 2] = plain[s.types[i]] end -- (a GameObject among them stays nil)
        fx_replaying = true
        pcall(s.m.call, s.m, pup.snd_sc, id, pup.root, table.unpack(a, 1, #s.types - 2))
        fx_replaying = false
    end
end
me.silence = function(pup)
    local snd = pup.snd
    pup.snd = nil
    if snd == nil or next(snd) == nil or pup.root == nil or pup.snd_sc == nil then return end
    -- after a load the container may be gone with the old scene
    local ok, alive = pcall(function() return pup.snd_sc:call("get_Valid") and pup.root:call("get_Valid") end)
    if not ok or alive ~= true then return end
    for id in pairs(snd) do me.stop_one(pup, id) end
end

-- Played through our own player's sound container (the same character: the same trigger list) with the
-- partner's copy as the source object, the way the game starts our own: the trigger's joint (a foot, a
-- hand) is found on the copy's skeleton and the container picks the floor material and our status
-- switches itself. A character other than ours may have triggers we don't know: those are silent.
-- (modified build) the partner's sounds (body, gun) aren't played here when their character is more than
-- SOUND_FAR m from ours: far ahead, their shots and steps were heard as if they were close
me.SOUND_FAR = 40.0
me.SHOT_MIN_DIST = 8.0 -- (mod27) the partner's shots sound at least this far away (quieter than ours)
me.partner_far = function(pup)
    local ok, d = pcall(function()
        local a = pup.root:call("get_Transform"):call("get_Position")
        local b = me.go:call("get_Transform"):call("get_Position")
        return (a - b):length()
    end)
    return ok and type(d) == "number" and d > me.SOUND_FAR
end

me.play_body_sound = function(p, id)
    local pup = p.puppet
    if not cfg.body_sounds or pup == nil or pup.state ~= "ready" or not pup.visible or me.player_sc == nil then return end
    if me.partner_far(pup) then me.silence(pup) return end
    if pup.snd == nil or pup.snd_sc ~= me.player_sc then
        me.silence(pup)
        pup.snd, pup.snd_sc = {}, me.player_sc
    end
    pup.snd[id] = true
    fx_replaying = true
    pcall(M_SND_FULL.call, M_SND_FULL, me.player_sc, id, pup.root, nil, 0xFFFFFFFF, false, 0, 1, nil, nil, nil, nil)
    fx_replaying = false
end
me.stop_body_sound = function(p, id)
    local pup = p.puppet
    if pup == nil or pup.snd == nil or pup.root == nil then return end
    if id == 0 then me.silence(pup) return end
    if pup.snd[id] then
        pup.snd[id] = nil
        me.stop_one(pup, id)
    end
end

-- Played through our own gun's sound container (it has the gun sound banks loaded), placed at the
-- partner's hand. A gun we don't carry may have no bank loaded here; then it's silent.
-- (mod25) the sound container of our own copy of the partner's gun (we carry it: its sound bank is
-- loaded), found by its mesh among our arm* objects and kept per gun. Through our gun in hand alone, a
-- partner's shot with another gun was silent.
me.sc_by_mesh = {}
me.sc_for_mesh = function(mesh_path)
    if mesh_path == nil or mesh_path == "" or me.go == nil then return nil end
    local hit = me.sc_by_mesh[mesh_path]
    if hit ~= nil then
        -- (mod41) a miss is kept 5 s too (each partner gun sound walked all our weapons)
        if hit and hit.go_addr == me.go_addr and (hit.sc ~= nil or now() < (hit.t or 0)) then return hit.sc end
    end
    local found
    pcall(function()
        local c = me.go:call("get_Transform"):call("get_Child")
        while c and found == nil do
            local cgo = c:call("get_GameObject")
            if (cgo:call("get_Name") or ""):match("^arm") then
                local function mesh_of(g)
                    local m = g:call("getComponent(System.Type)", TYPE_MESH)
                    local h = m and m:call("getMesh")
                    return h and h:call("get_ResourcePath") or ""
                end
                local same = mesh_of(cgo) == mesh_path
                if not same then
                    local cc = c:call("get_Child")
                    while cc and not same do
                        same = mesh_of(cc:call("get_GameObject")) == mesh_path
                        cc = cc:call("get_Next")
                    end
                end
                if same then found = cgo:call("getComponent(System.Type)", TYPE_SOUND) end
            end
            c = c:call("get_Next")
        end
    end)
    me.sc_by_mesh[mesh_path] = { sc = found, go_addr = me.go_addr, t = now() + 5 }
    return found
end

local function play_partner_sound(p, id, sc_override)
    local pup = p.puppet
    if not cfg.shot_fx or pup == nil or pup.state ~= "ready" or not pup.visible then return end
    -- (mod57, mod58) by weapon ID: the same gun with another skin has another mesh
    local sc = sc_override or ext.gunfx.sc_of(p.gun_id) or (p.weapon and me.sc_for_mesh(p.weapon.mesh)) or me.weapon_sc or me.player_sc
    local pos = pup:hand_position()
    if sc == nil or pos == nil then return end
    if me.partner_far(pup) then return end
    -- (mod27) a little quieter than our own shots: the game has no volume for one sound, so it's played at
    -- least SHOT_MIN_DIST m from us in the partner's direction (the game's distance fade lowers it, and
    -- the side it comes from stays right). Right next to us their shots were as loud as ours: deafening.
    pcall(function()
        local my = me.go:call("get_Transform"):call("get_Position")
        local d = pos - my
        local len = d:length()
        local min_d = me.SHOT_MIN_DIST or 8.0
        if len < min_d then
            if len < 0.05 then d, len = Vector3f.new(0, 0, 1), 1 end
            pos = my + d * (min_d / len)
        end
    end)
    fx_replaying = true
    pcall(M_SND_AT.call, M_SND_AT, sc, id, pos, nil, 0xFFFFFFFF, 1, nil, nil, nil, nil)
    fx_replaying = false
end

-- (mod57) The partner's shots, from the game's own calls. Up to now a shot was guessed from the muzzle effect and
-- from sounds whose source is the gun, and played through "our gun with the same mesh": another gun, or the same one
-- with a skin, was silent, and where the bullets went was never sent at all.
--   FIRE: PlayerGun.onFire of our gun: weapon ID, the shot's sound, where the muzzle is.
--   IMPACT: EPVExpertObjectLandingCustom.playForShell, the call that draws a bullet's hit (sparks, dust, hole) and
--   nothing else: made again on the partner's side with the same arguments. It does no damage.
ext.gunfx = (function()
    local G = { n = {}, trails = {}, spots = {}, spot_i = 0 }
    -- a crash can't be caught from here: the first hit drawn leaves a mark, taken away 10 s later. Still there at
    -- the next start: the game closed right after it, and hits stay off
    local MARK = "re9coop_hit_try.txt"
    pcall(function()
        if fs.read(MARK) == "trying" then
            G.off = true
            fs.write(MARK, "off")
            say("the game closed right after drawing a partner's bullet hit: that stays off (to try again, untick and tick 'Partner's muzzle flash and gun sounds')")
        elseif fs.read(MARK) == "off" then
            G.off = true
        end
    end)
    G.again = function()
        G.off, G.bad = nil, {}
        for n, l in pairs(G.loaded) do
            if l.state == "none" then G.loaded[n] = nil end
        end
        pcall(fs.write, MARK, "")
        pcall(fs.write, "re9coop_gun_try.txt", "")
    end
    local T_LAND, T_SHELL = sdk.typeof("app.EPVExpertObjectLandingCustom"), sdk.typeof("app.ShellBase")
    local function note(what, fmt, ...)
        local n = (G.n[what] or 0) + 1
        G.n[what] = n
        if n <= 3 or n % 100 == 0 then ext.dbg("shots: %s #%d " .. fmt, what, n, ...) end
    end
    local function valid(o)
        if o == nil then return false end
        local ok, v = pcall(o.call, o, "get_Valid")
        return ok and v == true
    end
    local function finite(v) return v.x == v.x and v.y == v.y and v.z == v.z and math.abs(v.x) + math.abs(v.y) + math.abs(v.z) < 1e6 end

    G.container = function(own)
        local ok, sc = pcall(own.gun.call, own.gun, "get_SoundContainer")
        return ok and sc or own.go:call("getComponent(System.Type)", TYPE_SOUND)
    end
    -- the sound of the shot we've just sent: not sent again; where the game plays it is learned (1: our player's
    -- container, 2: the gun's)
    G.is_shot = function(args)
        local sh = me.shot
        if sh == nil or sdk.to_int64(args[3]) & 0xFFFFFFFF ~= sh.id or os.clock() - sh.t > 0.4 then return false end
        local src, sc = sdk.to_int64(args[4]), sdk.to_int64(args[2])
        if not me.is_gun(src) and src ~= me.go_addr and sc ~= me.sc_addr then return false end
        me.shot_kind = sc == me.sc_addr and 1 or 2
        return true
    end
    local function trigger_of(gun)
        local ok, id = pcall(gun.call, gun, "get_UseSoundTrgShot")
        if ok and type(id) == "number" and id ~= 0 then return id & 0xFFFFFFFF end
        ok, id = pcall(function() return gun:call("get_SoundTrgShot"):call("get_Hash") end)
        return ok and type(id) == "number" and id & 0xFFFFFFFF or 0
    end

    -- ours, going out
    local function on_fire(args)
        if me.go == nil or #fx_out >= 32 then return end
        pcall(function()
            local gun = sdk.to_managed_object(args[2])
            local go = gun:call("get_GameObject")
            if not me.is_gun(go:get_address()) then
                local o = gun:call("get_OwnerGameObject")
                if o == nil or o:get_address() ~= me.go_addr then return end
            end
            -- a shotgun's onFire may call the one all guns have: one shot
            local t, a = os.clock(), gun:get_address()
            if G.last_a == a and t - (G.last_t or 0) < 0.03 then return end
            G.last_a, G.last_t = a, t
            local id, pos = trigger_of(gun), gun:call("getMuzzleJointPosition")
            me.shot = { id = id, t = t }
            local name = go:call("get_Name") or ""
            fx_out[#fx_out + 1] = string.pack("<Bs1I4Bfff", MSG.FIRE, name:sub(1, 40), id, me.shot_kind or 0, pos.x, pos.y, pos.z)
            note("fired", "%s sound %d (played by %s)", name, id, me.shot_kind == 1 and "the player" or me.shot_kind == 2 and "the gun" or "?")
        end)
    end
    for _, tn in ipairs({ "app.PlayerGun", "app.PlayerShotgun", "app.PlayerMagazineGun", "app.PlayerRocketLauncher" }) do
        local td = sdk.find_type_definition(tn)
        local m = td and td:get_method("onFire")
        if m then sdk.hook(m, on_fire, nil) end
    end
    local M_LAND = sdk.find_type_definition("app.EPVExpertObjectLandingCustom")
    M_LAND = M_LAND and M_LAND:get_method("playForShell")
    if M_LAND then
        sdk.hook(M_LAND, function(args)
            if fx_replaying or me.go == nil or #fx_out >= 32 then return end
            pcall(function()
                local shell = sdk.to_managed_object(args[2]):call("get_GameObject"):call("getComponent(System.Type)", T_SHELL)
                if shell == nil then return end
                local mine = false
                for _, m in ipairs({ "get_Owner", "get_GenerateOwner" }) do
                    local o = shell:call(m)
                    local a = o and o:get_address() or 0
                    if a ~= 0 and (a == me.go_addr or me.is_gun(a)) then mine = true end
                end
                if not mine then note("someone else's hit", "") return end
                local p, n = sdk.to_valuetype(args[3], "via.vec3"), sdk.to_valuetype(args[4], "via.vec3")
                local sid = shell:call("get_ShellID")
                sid = sid and sid:call("ToString") or ""
                fx_out[#fx_out + 1] = string.pack("<BffffffI4I4s1", MSG.IMPACT, p.x, p.y, p.z, n.x, n.y, n.z,
                    sdk.to_int64(args[5]) & 0xFFFFFFFF, sdk.to_int64(args[6]) & 0xFFFFFFFF, sid:sub(1, 60))
                note("hit", "%s at %.1f %.1f %.1f", sid, p.x, p.y, p.z)
            end)
        end, nil)
    end

    -- (mod58) The partner's guns are loaded here for their sound: each gun of theirs we don't carry is made from the
    -- game's own weapon catalog, off the map, not drawn, everything on it switched off but its sound container (which
    -- loads the gun's sound bank). Known from the list each player sends, so it's ready before the first shot.
    G.loaded, G.want, G.guns_sent = {}, {}, ""
    local MARK2 = "re9coop_gun_try.txt"
    -- (mod59) by name: "trying:arm0104,...;bad:arm0201,...". Still "trying" at the next start: the game closed with
    -- those just made (or just taken away), and only those stay off.
    G.bad = {}
    local function save_mark(trying)
        local t, b = {}, {}
        for n in pairs(trying or {}) do t[#t + 1] = n end
        for n in pairs(G.bad) do b[#b + 1] = n end
        pcall(fs.write, MARK2, "trying:" .. table.concat(t, ",") .. ";bad:" .. table.concat(b, ","))
    end
    G.risk = function(name)
        G.at_risk = G.at_risk or {}
        G.at_risk[name] = true
        G.mark2_till = now() + 8
    end
    pcall(function()
        local m = fs.read(MARK2) or ""
        local tr, bad = m:match("^trying:([^;]*);bad:(.*)$")
        for n in (bad or ""):gmatch("arm%d+") do G.bad[n] = true end
        if tr and tr ~= "" then
            for n in tr:gmatch("arm%d+") do G.bad[n] = true end
            say("the game closed right after loading a partner's gun (%s): its own sound stays off (untick and tick 'Partner's muzzle flash and gun sounds' to try again)", tr)
            save_mark()
        end
    end)
    -- its weapon ID, whatever follows it in the object's name
    G.wid = function(name) return type(name) == "string" and name:match("^arm%d+") or name end
    G.gun_of = function(name)
        if name == nil or me.guns == nil then return nil end
        if me.guns[name] then return me.guns[name] end
        for n, g in pairs(me.guns) do
            if G.wid(n) == G.wid(name) then return g end
        end
    end
    -- does that gun's container know the sound? nil: can't tell
    local function knows(l, id)
        if l.ids == nil then
            local ids, n = {}, 0
            pcall(function()
                local list = l.sc:call("get_AllTriggerInfoListData")
                for i = 0, list:call("get_Count") - 1 do
                    for _, x in ipairs(elements(list:call("get_Item", i):get_field("_TriggerInfoList")) or {}) do
                        local v = x:get_field("_TriggerId")
                        if v then ids[v & 0xFFFFFFFF], n = true, n + 1 end
                    end
                end
            end)
            if n == 0 then -- not read, or not loaded yet: asked again, three times at most
                l.ids_try = (l.ids_try or 0) + 1
                if l.ids_try >= 3 then l.ids = false end
                return nil
            end
            l.ids = ids
            note("gun's sounds", "%d", n)
        end
        if l.ids == false then return nil end
        return l.ids[id] == true
    end
    local function catalog_prefab(name)
        local fd = sdk.find_type_definition("app.WeaponID"):get_field(name)
        local wid = fd and fd:get_data(nil)
        local em = sdk.get_managed_singleton("app.EquipmentManager")
        local cat = em and em:call("get_WeaponCatalog")
        if wid == nil or cat == nil or not cat:call("containsKey", wid) then return nil end
        pcall(em.call, em, "addWeaponCatalogReference", wid)
        local v = cat:call("getValue", wid, nil)
        if v and v:get_type_definition():get_full_name() ~= "via.Prefab" then v = v:get_field("_Prefab") end
        return v
    end
    G.load_step = function(name, l)
        if l.pf == nil then
            l.pf = catalog_prefab(name)
            if l.pf == nil then
                l.state = "none"
                note("gun to load", "%s isn't in this game's catalog", name)
                return
            end
            -- (the loader keeps a raw pointer to a prefab on standby: never freed)
            l.pf:add_ref_permanent()
            if not l.pf:call("get_Standby") then l.pf:call("set_Standby", true) end
            l.t = now()
            return
        end
        if not l.pf:call("get_Ready") then
            if now() - l.t > 30 then l.state = "none" note("gun to load", "%s never got ready", name) end
            return
        end
        G.risk(name)
        save_mark(G.at_risk)
        l.state = "none" -- (unless all of it goes well)
        local at = me.go:call("get_Transform"):call("get_Position") + Vector3f.new(0, -60, 0)
        local go = l.pf:call("instantiate(via.vec3)", at)
        if go == nil then return end
        l.go = go:add_ref()
        go:call("set_DrawSelf", false)
        for _, c in ipairs(elements(go:call("get_Components")) or {}) do
            local tn = c:get_type_definition():get_full_name()
            if not tn:match("^soundlib%.") and not tn:match("[Ss]ound") and tn ~= "via.Transform" and tn ~= "via.simplewwise" then
                pcall(c.call, c, "set_Enabled", false)
            end
        end
        l.sc = go:call("getComponent(System.Type)", TYPE_SOUND)
        l.state, l.t = l.sc and "up" or "none", now()
        note("gun loaded", "%s, sounds %s", name, l.sc and "yes" or "no")
    end
    G.load_tick = function(t)
        if G.mark2_till and t > G.mark2_till then
            G.mark2_till, G.at_risk = nil, nil
            save_mark()
        end
        if t < (G.load_t or 0) or me.go == nil then return end
        G.load_t = t + 0.5
        -- ours, told when they change and every 20 s (someone may have just come in)
        local names, cur = {}, ""
        for n, g in pairs(me.guns or {}) do
            names[#names + 1] = n
            if g.go:get_address() == me.weapon_go_addr then cur = n end
        end
        table.sort(names)
        local list = cur .. "|" .. table.concat(names, ",")
        if #names > 0 and #fx_out < 32 and (list ~= G.guns_sent or t > (G.guns_t or 0)) then
            G.guns_sent, G.guns_t = list, t + 20
            fx_out[#fx_out + 1] = string.pack("<Bs2", MSG.GUNS, list)
        end
        if not cfg.shot_fx or (in_cutscene and in_cutscene()) or t - (me.loaded_at or 0) < 5 then return end
        for name in pairs(G.want) do
            local l = G.loaded[name]
            if l == nil and not G.bad[name] and not G.gun_of(name) then
                local n = 0
                for _ in pairs(G.loaded) do n = n + 1 end
                if n >= 12 then return end
                l = { state = "loading" }
                G.loaded[name] = l
            end
            if l and l.state == "loading" then -- one at a time
                ext.later(function()
                    if me.go == nil or G.loaded[name] ~= l or l.state ~= "loading" then return end
                    local ok, err = pcall(G.load_step, name, l)
                    if not ok then l.state = "none" note("gun to load", "%s failed: %s", name, tostring(err)) end
                end)
                return
            end
        end
    end
    G.guns = function(p, data)
        local _, list = string.unpack("<Bs2", data)
        local cur, all = list:match("^([^|]*)|(.*)$")
        if cur == nil then return end
        if cur ~= "" then p.gun_id = cur end
        for n in all:gmatch("arm%d+") do G.want[n] = true end
    end
    -- the sound container of a partner's gun: our own one of that kind, or the one loaded for it
    G.sc_of = function(name)
        local own = G.gun_of(name)
        if own and valid(own.gun) then -- (mod59) one just put away or swapped is still in the list for up to 1 s
            local sc = G.container(own)
            if valid(sc) then return sc, "our own one" end
        end
        local l = name and G.loaded[G.wid(name)]
        if l and l.state == "up" and now() - l.t > 1.0 and valid(l.sc) then return l.sc, "theirs, loaded here", l end
        return nil
    end

    -- the partner's, coming in: their gun if we have it (above), or the nearest kind (arm00xx pistols, arm01xx shotguns...)
    local function gun_like(name)
        local guns = me.guns or {}
        local mine = G.gun_of(name)
        if mine then return mine, true end
        local any
        for n, g in pairs(guns) do
            if n:sub(1, 5) == name:sub(1, 5) then return g, false end
            if any == nil or g.go:get_address() == me.weapon_go_addr then any = g end
        end
        return any, false
    end
    G.fire = function(p, data)
        local _, name, id, kind, x, y, z = string.unpack("<Bs1I4Bfff", data)
        p.gun_id, p.fires = name, true
        local at = Vector3f.new(x, y, z)
        if not cfg.shot_fx or p.puppet == nil or not finite(at) then return end
        p.muzzle_at, p.muzzle_t = at, now()
        p.puppet:flash(now(), at)
        ext.later(function()
            if me.go == nil or p.puppet == nil then return end
            if name:match("^arm%d") then G.want[G.wid(name)] = true end
            local sc, what, l = G.sc_of(name)
            if l and id ~= 0 and knows(l, id) == false then
                note("not that gun's sound", "%s: %d", name, id)
                sc = nil
            end
            if sc then -- (mod58) their very gun
                if p.snd_id == id and now() - (p.snd_t or -9) < 0.15 then return end
                if (me.shot_kind or kind) == 1 and l == nil then sc = me.player_sc end
                note("partner fired", "%s: sound %d by %s", name, id, what)
                if id ~= 0 then G.play(p, id, sc) end
                return
            end
            local own, same = gun_like(name)
            local sound = id
            if own and (not same or id == 0) then sound = trigger_of(own.gun) end
            -- heard already as one of the gun's sounds, just before
            if p.snd_id == id and now() - (p.snd_t or -9) < 0.15 and same then return end
            local k = me.shot_kind or (kind ~= 0 and kind) or 2
            local sc = (k == 1 or own == nil) and me.player_sc or G.container(own)
            note("partner fired", "%s: sound %d by %s", name, sound, own == nil and "our player (no gun here)" or same and "our own one" or "another gun of ours")
            if sound ~= 0 then G.play(p, sound, sc) end
        end)
    end
    -- who can draw a hit here: the bullets of our guns wait in the scene, each with that component
    local function lander(sid)
        local t = now()
        if G.comps == nil or t >= G.comps_t then
            G.comps, G.comps_t = {}, t + 5
            local sm = sdk.get_native_singleton("via.SceneManager")
            local scene = sm and sdk.call_native_func(sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
            local list = scene and scene:call("findComponents(System.Type)", T_LAND)
            for _, c in ipairs(elements(list) or {}) do
                pcall(function()
                    local shell = c:call("get_GameObject"):call("getComponent(System.Type)", T_SHELL)
                    local id = shell and shell:call("get_ShellID")
                    local n = id and id:call("ToString")
                    if n and G.comps[n] == nil then G.comps[n] = { c = c, id = id } G.comps[#G.comps + 1] = G.comps[n] end
                end)
            end
        end
        local best = G.comps[sid]
        for i = 1, #G.comps do
            if best then break end
            best = G.comps[i]
        end
        if best and not valid(best.c) then G.comps = nil return nil end
        return best
    end
    -- something still to hang the effect on (the game gives the object that was hit)
    local function spot(at)
        G.spot_i = G.spot_i % 12 + 1
        local go = G.spots[G.spot_i]
        if go == nil then
            go = M_GO_CREATE:call(nil, "re9coop_hit" .. G.spot_i)
            if go == nil then return nil end
            go = go:add_ref()
            G.spots[G.spot_i] = go
        end
        go:call("get_Transform"):call("set_Position", at)
        return go
    end
    G.impact = function(p, data)
        local _, x, y, z, nx, ny, nz, mat, attr, sid = string.unpack("<BffffffI4I4s1", data)
        local at, n = Vector3f.new(x, y, z), Vector3f.new(nx, ny, nz)
        if not cfg.shot_fx or me.go == nil or not finite(at) or not finite(n) then return end
        if cfg.shot_trail and p.muzzle_at and now() - p.muzzle_t < 0.6 and #G.trails < 24 then
            G.trails[#G.trails + 1] = { a = p.muzzle_at, b = at, till = now() + 0.08 }
        end
        ext.later(function()
            if me.go == nil or (at - me.go:call("get_Transform"):call("get_Position")):length() > 60 then return end
            if G.rig == nil then
                G.rig = light_rig(at)
                rig_enable(G.rig, false, false, false)
            end
            if G.rig and G.rig.point then
                local pt = G.rig.point
                G.rig.go:call("get_Transform"):call("set_Position", at + n * 0.1)
                pt:call("set_Color", Vector3f.new(1.0, 0.72, 0.38))
                pt:call("set_ShadowEnable", false)
                pt:call("set_Radius", 2.0)
                pt:call("set_Intensity", 500.0)
                pt:call("set_Enabled", true)
                G.rig_until = now() + 0.05
            end
            if G.off then return end
            local l = lander(sid)
            local go = l and spot(at)
            note("partner's hit", "%s at %.1f %.1f %.1f, drawn by %s", sid, x, y, z, l and l.id:call("ToString") or "nobody here")
            if go == nil then return end
            if not G.marked then
                G.marked, G.mark_till = true, now() + 10
                pcall(fs.write, MARK, "trying")
            end
            fx_replaying = true
            local ok, err = pcall(M_LAND.call, M_LAND, l.c, at, n, mat, attr, l.id, go)
            fx_replaying = false
            if not ok then -- never insist on a call that fails
                G.off = true
                ext.dbg("shots: drawing a hit failed, off until the next start: %s", tostring(err))
            end
        end)
    end
    G.draw = function()
        local t = now()
        if G.mark_till and t > G.mark_till then
            G.mark_till = nil
            pcall(fs.write, MARK, "")
        end
        if G.rig_until and t >= G.rig_until then
            G.rig_until = nil
            if G.rig and G.rig.point then G.rig.point:call("set_Enabled", false) end
        end
        for i = #G.trails, 1, -1 do
            local l = G.trails[i]
            if t >= l.till then
                table.remove(G.trails, i)
            else
                -- in pieces: the ones behind the camera have no place on the screen
                local prev
                for k = 0, 8 do
                    local sp = draw.world_to_screen(l.a + (l.b - l.a) * (k / 8))
                    if sp and prev then draw.line(prev.x, prev.y, sp.x, sp.y, 0x9060C8FF) end
                    prev = sp
                end
            end
        end
    end
    -- the scene goes: nothing of it is kept
    G.reset = function()
        for i, go in pairs(G.spots) do pcall(destroy_go, go) G.spots[i] = nil end
        if G.rig then pcall(destroy_go, G.rig.go) end
        G.rig, G.rig_until, G.comps, G.trails = nil, nil, nil, {}
        me.guns, me.shot = nil, nil
        for n, l in pairs(G.loaded) do
            if l.go then G.risk(n) end
        end
        if G.at_risk then save_mark(G.at_risk) end
        for _, l in pairs(G.loaded) do
            if l.go then pcall(destroy_go, l.go) end
        end
        G.loaded, G.guns_sent = {}, "" -- (made again after the load: G.want stays)
    end
    G.play = play_partner_sound
    return G
end)()
re.on_frame(function()
    pcall(ext.gunfx.draw)
    pcall(ext.gunfx.load_tick, now())
end)

-- A load screen or chapter change can tear down scene objects, ours included; never keep
-- references across it.
on_player_lost = function()
    for _, p in pairs(peers) do
        if p.puppet then p.puppet:destroy() p.puppet = nil end
        p.snaps = {}
    end
    -- (mod41) our player re-detected in the same scene (a view switch rebuilds the body): the scene's
    -- objects are alive, so enemy and NPC copies get their AI back before they're forgotten. Forgotten
    -- with it off, they stood frozen (or ran invisible) for the rest of the scene.
    local alive = me.redetect_same == true and not ext.unloading
    pcall(ext.gunfx.reset)
    if alive and ext.npc and ext.npc.release_all then pcall(ext.npc.release_all, true) end
    if enemies_reset then enemies_reset(alive) end
    if world_reset then world_reset() end
    if gimmick_reset then gimmick_reset() end
    if story_reset then story_reset() end
    if ext.box_reset then ext.box_reset() end
    -- (modified build) the other caches of scene objects too: held through the unload, they were used
    -- on objects the game had freed (stale joints, NPC contexts, triggers, the ground controller)
    if ext.scene_caches_reset then pcall(ext.scene_caches_reset) end
end

-- (mod42) a must-arrive message Steam refused (its send queue full: the host's world going out after a
-- save) was lost for good: a door, a pickup, a story step, a key, an enemy's owner or death never came.
-- Kept and sent again, in order, at most 30 s; while some wait, new ones queue behind them.
ext.ctrl_retry = {}
local function send_ctrl(data, to)
    if net == nil then return end
    local q = ext.ctrl_retry
    local known = to == nil or peers[to] ~= nil -- (a member not met yet: sent straight, never queued)
    if #q > 0 and next(peers) ~= nil and known then
        if #q < 4000 then q[#q + 1] = { data = data, to = to, t = os.clock() } end
        return
    end
    local n = net.send(data, true, CH_CTRL, to) or 0
    stats.tx, stats.tx_bytes = stats.tx + n, stats.tx_bytes + #data * n
    if n <= 0 and next(peers) ~= nil and known then q[#q + 1] = { data = data, to = to, t = os.clock() } end
end
ext.ctrl_flush = function()
    local q = ext.ctrl_retry
    if #q == 0 or net == nil then return end
    local t = os.clock()
    local i, sent = 1, 0
    while i <= #q and sent < 200 do
        local m = q[i]
        if t - m.t > 30 or next(peers) == nil or (m.to ~= nil and peers[m.to] == nil) then
            i = i + 1 -- too old, or nobody to send it to
        else
            local n = net.send(m.data, true, CH_CTRL, m.to) or 0
            if n <= 0 then break end
            stats.tx, stats.tx_bytes = stats.tx + n, stats.tx_bytes + #m.data * n
            i, sent = i + 1, sent + 1
        end
    end
    if i > 1 then
        local n = #q
        table.move(q, i, n, 1)
        for k = n - i + 2, n do q[k] = nil end
    end
    ext.ctrl_retried = (ext.ctrl_retried or 0) + sent
end
re.on_frame(function() pcall(ext.ctrl_flush) end)
re.on_frame(function()
    if ext.ver_warn and next(peers) ~= nil then
        pcall(draw.text, ext.ver_warn, 20, 60, 0xFF3030FF)
    end
end)
ext.Puppet = Puppet
ext.peers = peers
ext.send_ctrl = send_ctrl
ext.save_cfg = save_cfg
ext.now = now
ext.say = say
ext.MAX_PLAYERS = 4

local function announce(to)
    send_ctrl(msg_hello(), to)
    if me.appear then send_ctrl(me.appear_blob, to) end
    if me.weapon_blob then send_ctrl(me.weapon_blob, to) end
    if ext.lobby_announce then ext.lobby_announce(to) end
end

local function on_ctrl(from, data)
    local kind = string.byte(data, 1)
    local p = peer(from)
    if kind == MSG_HELLO then
        local _, proto, ver, name = string.unpack("<BBs2s2", data)
        p.proto, p.name = proto, (from == LOOPBACK_ID) and ("Echo of " .. name) or name
        if proto ~= PROTO then say("%s runs co-op %s (protocol %d, we have %d)", name, ver, proto, PROTO)
        elseif ver ~= VERSION and from ~= LOOPBACK_ID then
            -- same protocol, other build: the modified fixes only work when both run the same file
            say("WARNING: %s runs co-op %s, we have %s: use the same re9coop_main.lua", name, ver, VERSION)
        end
        -- (mod42) kept, and shown on screen while it lasts (a line in the log went unnoticed)
        p.ver = ver
        if from ~= LOOPBACK_ID and (proto ~= PROTO or ver ~= VERSION) then
            ext.ver_warn = string.format("CO-OP: %s runs %s, you run %s. Use the same re9coop_main.lua!", name, ver, VERSION)
        elseif from ~= LOOPBACK_ID then
            ext.ver_warn = nil
        end
    elseif kind == MSG_APPEAR then
        local ok, a = pcall(read_appear, data)
        if not ok then return end
        -- the joint list counts too: the same look on a new player object can come with its joints in
        -- another order, and a copy built for the old order put every pose on the wrong joints (it stood
        -- frozen in an odd pose while it moved about)
        local key = appearance_key(a) .. "|" .. table.concat(a.names, ",")
        if p.appear_key ~= key then
            p.appear, p.appear_key = a, key
            if p.puppet then p.puppet:destroy() p.puppet = nil end
        end
    elseif kind == MSG_WEAPON then
        local _, mesh, mat, pj, px, py, pz, rw, rx, ry, rz = string.unpack("<Bs2s2s1fffffff", data)
        p.weapon = { mesh = mesh, mat = mat, pj = pj, px = px, py = py, pz = pz, rw = rw, rx = rx, ry = ry, rz = rz }
    elseif kind == MSG_SHOT then
        if cfg.shot_fx and p.puppet then
            p.puppet:flash(now())
            -- (mod40) a gun we don't carry has no sound bank loaded here: its shots were silent. Our own
            -- gun's shot plays for it instead (known once we've fired ours in this scene).
            local lg = me.last_gun
            -- (only while that gun is still one of ours: its sound container lives with it)
            if not p.fires and lg and lg.go_addr == me.go_addr and lg.sc and me.is_gun(lg.gun or 0)
                and not (p.weapon and me.sc_for_mesh(p.weapon.mesh)) then
                play_partner_sound(p, lg.id, lg.sc)
            end
        end
    elseif kind == MSG_SOUND then
        local _, id = string.unpack("<BI4", data)
        p.snd_id, p.snd_t = id, now()
        play_partner_sound(p, id)
    elseif kind == MSG.FIRE then
        ext.gunfx.fire(p, data)
    elseif kind == MSG.IMPACT then
        ext.gunfx.impact(p, data)
    elseif kind == MSG.GUNS then
        ext.gunfx.guns(p, data)
    elseif kind == MSG.AWAY then
        if ext.foes_away then ext.foes_away(from, data) end
    elseif kind == MSG.ARMS and ext.arms_ctrl then
        ext.arms_ctrl(from, data)
    elseif kind == MSG.BODY_SOUND then
        local _, id = string.unpack("<BI4", data)
        me.play_body_sound(p, id)
    elseif kind == MSG.BODY_STOP then
        local _, id = string.unpack("<BI4", data)
        me.stop_body_sound(p, id)
    elseif kind == MSG_REQ_APPEAR then
        if from ~= LOOPBACK_ID then announce(from) end
    elseif kind == MSG_PING then
        local _, t = string.unpack("<Bd", data)
        if from ~= LOOPBACK_ID then send_ctrl(string.pack("<Bd", MSG_PONG, t), from) end
    elseif kind == MSG_PONG then
        local _, t = string.unpack("<Bd", data)
        p.rtt = now() - t
    elseif kind == MSG_BYE then
        ext.last_bye = { id = from, t = now() } -- (mod43)
        drop_peer(from)
    elseif kind >= MSG_ENEMY and kind <= MSG_ENEMY_PRESENCE and enemy_ctrl then
        enemy_ctrl(from, kind, data)
    elseif ext.old_world and (kind == MSG_DOOR or kind == MSG_ITEM_TAKEN or kind == MSG.DOOR_ANGLE or kind == MSG.GIM_JOINT
        or kind == MSG_GIMMICK or kind == MSG_GIMMICK_FLAGS or kind == MSG.GIMMICK_TRIGGER or kind == MSG.CUT_PLAY
        or kind == MSG.BOX or kind == MSG.ENEMIES_DEAD) and ext.old_world(from) then
        return -- (mod52) from the world before the save we've just loaded
    elseif kind == MSG.ENEMIES_DEAD and enemy_ctrl then
        enemy_ctrl(from, kind, data)
    elseif (kind == MSG_DOOR or kind == MSG_ITEM_TAKEN or kind == MSG.DOOR_ANGLE or kind == MSG.GIM_JOINT) and world_ctrl then
        ext.later(function() world_ctrl(from, kind, data) end)
    elseif (kind == MSG_GIMMICK or kind == MSG_GIMMICK_FLAGS or kind == MSG.GIMMICK_TRIGGER) and gimmick_ctrl then
        gimmick_ctrl(from, kind, data)
    elseif kind == MSG.ELEVATOR and ext.elev then
        ext.later(function() ext.elev.ctrl(from, data) end)
    elseif kind == MSG.FLOWS and ext.flows_ctrl then
        ext.later(function() ext.flows_ctrl(from, data) end)
    elseif (kind == MSG_STORY or kind == MSG.STORY_FWD) and story_ctrl then
        ext.later(function() story_ctrl(from, kind, data) end)
    elseif kind == MSG.BOX and ext.box_ctrl then
        ext.box_ctrl(from, kind, data)
    elseif kind == MSG.SAVE and ext.saves_ctrl then
        ext.saves_ctrl(from, kind, data)
    elseif (kind == MSG.REVIVE or kind == MSG.RESCUE) and ext.life_ctrl then
        ext.life_ctrl(from, kind, data)
    elseif kind == MSG.RECIPES and ext.recipes_ctrl then
        ext.recipes_ctrl(from, kind, data)
    elseif kind == MSG.LOADED and ext.loaded_ctrl then
        ext.loaded_ctrl(from, kind, data)
    elseif (kind == MSG.CUTSCENE or kind == MSG.CUT_PLAY) and ext.cut_ctrl then
        ext.cut_ctrl(from, kind, data)
    elseif (kind == MSG.DROP or kind == MSG.DROP_TAKEN) and ext.drops_ctrl then
        ext.drops_ctrl(from, kind, data)
    elseif kind >= MSG.PLAY_REQ and kind <= MSG.WORLD and ext.fresh_ctrl then
        ext.fresh_ctrl(from, kind, data)
    elseif (kind == MSG.CHECK_REQ or kind == MSG.CHECK) and ext.check_ctrl then
        ext.check_ctrl(from, kind, data)
    elseif kind == MSG.SCENE then
        local _, chapter, scene, pos = string.unpack("<Bs1s1", data)
        p.scene, p.scene_chapter, p.scene_t = scene, chapter, now()
        p.light_bits = #data >= pos and string.unpack("<B", data, pos) or nil
    elseif kind == MSG.KEY_GIVE and ext.keys_ctrl then
        ext.keys_ctrl(from, data)
    elseif kind == MSG.LOBBY and ext.lobby_ctrl then
        ext.lobby_ctrl(from, kind, data)
    end
end

local function on_pose(from, data, t_now)
    local ok, s = pcall(read_pose, data)
    if not ok then return end
    local p = peer(from)
    -- clock offset = smallest (arrival - send) seen, slowly forgotten so drift is tracked
    local sample = t_now - s.t
    p.off = (p.off == nil) and sample or math.min(p.off + 0.0005, sample)
    -- (mod43) back after more than 10 s without a word (a network blip): the host sends its world again
    -- (mod46) not the first time we hear of them: that's a join, which sends it all by itself
    if #p.snaps > 0 and t_now - p.last > 10 then p.gap_back = true end
    p.last = t_now
    -- (mod68) p.folder: the chapter folder the partner is really in; p.chapter: ours, when both are parts of the
    -- same loaded world (ext.alias)
    local first, last = p.snaps[1], p.snaps[#p.snaps]
    if not (last and s.t <= last.t and last.t - s.t < 5) then -- (one that came late took them back)
        if p.folder ~= s.chapter and s.chapter ~= "" then
            if p.folder and last and s.t - last.t < 2 and s.t > last.t then
                p.seam = { from = p.folder, to = s.chapter, t = t_now, still = (s.pos - first.pos):length() < 0.3, tries = 0, at = 0 }
                ext.dbg("%s went from %s to %s with no load", p.name or from, p.folder, s.chapter)
            else
                p.seam, p.folders = nil, {} -- through a load: another world, perhaps
            end
            p.folder, p.folders = s.chapter, p.folders or {}
            p.folders[s.chapter] = true
        end
        p.chapter = ext.alias(from, s.chapter)
    end
    s.chapter = ext.alias(from, s.chapter)
    p.flags = s.flags
    local snaps = p.snaps
    if #snaps > 0 and s.t <= snaps[#snaps].t then return end -- old or duplicate
    snaps[#snaps + 1] = s
    while #snaps > 12 do table.remove(snaps, 1) end
    if p.appear == nil and t_now - p.asked > 2 then
        p.asked = t_now
        if from ~= LOOPBACK_ID then send_ctrl(string.pack("<B", MSG_REQ_APPEAR), from) end
    end
end

-- (mod68) One loaded world may have several chapter folders, and an elevator, a door or a scene takes a player from
-- one to the next with no load (Chap4_1020 -> Chap4_20). Everything here goes by the folder's name: with one player
-- across, they didn't see each other, what they did was dropped, and the guest was sent after the host through a
-- load screen. The folders each has been in since their last load are kept; with one in common it's the same
-- world, and what comes from the partner's folder is taken as from ours.
ext.one_world = function(from)
    local p = peers[from]
    if p == nil or p.folders == nil or me.go == nil or me.chapter == "" then return false end
    for f in pairs(p.folders) do if f == me.chapter or (me.folders or {})[f] then return true end end
    return false
end
ext.alias = function(from, chapter)
    if chapter == me.chapter or chapter == nil or chapter == "" or not ext.one_world(from) then return chapter end
    if peers[from].folders[chapter] or (me.folders or {})[chapter] then return me.chapter end
    return chapter
end
-- the chapter a message begins with (after its kind), or nil
ext.msg_chapter = function(data)
    local n = string.byte(data, 2)
    local c = n and n >= 5 and n < 40 and string.byte(data, 1) ~= MSG.WORLD and data:sub(3, 2 + n)
    return c and #c == n and c:match("^%a+%d*_%d+$") and c or nil
end
ext.localize = function(from, data)
    local c = ext.msg_chapter(data)
    local a = c and ext.alias(from, c)
    if a == c then return data end
    return data:sub(1, 1) .. string.pack("<s1", a) .. data:sub(3 + #c)
end

local function receive()
    if net == nil then return end
    local t_now = now()
    -- (mod68) sent just after the partner crossed, before their first pose from there: kept until it comes (1 s)
    local held = ext.held or {}
    ext.held = {}
    local waits = {}
    local function take(m)
        local c = ext.msg_chapter(m.data)
        m.t = m.t or t_now
        if waits[m.from] or (c and t_now - m.t < 1 and ext.one_world(m.from) and peers[m.from].folder ~= c
            and not peers[m.from].folders[c] and ext.alias(m.from, c) ~= me.chapter) then
            waits[m.from] = true -- the ones after it too: in order
            ext.held[#ext.held + 1] = m
            return
        end
        ext.try("message " .. tostring(string.byte(m.data, 1)) .. " error", on_ctrl, m.from, ext.localize(m.from, m.data)) -- (mod61) said, not swallowed
    end
    for _, m in ipairs(held) do take(m) end
    for _, m in ipairs(net.recv(CH_CTRL, 64)) do
        stats.rx, stats.rx_bytes = stats.rx + 1, stats.rx_bytes + #m.data
        take(m)
    end
    for _, m in ipairs(net.recv(CH_POSE, 256)) do
        stats.rx, stats.rx_bytes = stats.rx + 1, stats.rx_bytes + #m.data
        ext.try("pose error", on_pose, m.from, m.data, t_now)
    end
    for _, m in ipairs(net.recv(CH_ENEMY, 512)) do
        stats.rx, stats.rx_bytes = stats.rx + 1, stats.rx_bytes + #m.data
        if string.byte(m.data, 1) == MSG.NPC then
            if ext.npc then ext.try("NPC message error", ext.npc.recv, m.from, m.data, t_now) end
        elseif string.byte(m.data, 1) == MSG.NPC_OWNERS then
            if ext.npc then pcall(ext.npc.recv_owners, m.from, ext.localize(m.from, m.data)) end
        elseif enemy_recv then
            ext.try("enemy message error", enemy_recv, m.from, ext.localize(m.from, m.data), t_now)
        end
    end
end

-- Sample the snapshot buffer at render time (sender's clock) and drive the puppet.
local function update_peer(p, t_now)
    if p.appear == nil or me.go == nil then return end
    if p.puppet == nil then p.puppet = Puppet.new(p.id == LOOPBACK_ID and "echo" or p.id, p.appear) end
    local pup = p.puppet
    pup:build_step()
    if pup.state ~= "ready" then return end
    if p.weapon then pup:set_weapon(p.weapon) end
    pcall(pup.weapon_fallback, pup, t_now) -- (mod48)
    pup:update_fx(t_now)
    local snaps = p.snaps
    local stale = t_now - p.last > 5
    local same_place = p.chapter == me.chapter
    local last = snaps[#snaps]
    local cutscene = (last and last.flags and last.flags & FLAG_CUTSCENE ~= 0) or (in_cutscene and in_cutscene())
    pup:set_visible(#snaps > 0 and not stale and same_place and not cutscene)
    if #snaps == 0 or stale or not same_place or cutscene then return end
    local rt = t_now - p.off - cfg.interp_delay
    local a, b = snaps[#snaps], snaps[#snaps]
    for i = #snaps - 1, 1, -1 do
        if snaps[i].t <= rt then a, b = snaps[i], snaps[i + 1] break end
        a, b = snaps[i], snaps[i]
    end
    local f = 0
    if b.t > a.t then f = math.max(0, math.min(1, (rt - a.t) / (b.t - a.t))) end
    local pos = a.pos + (b.pos - a.pos) * f
    local rot = a.rot:slerp(b.rot, f)
    if p.id == LOOPBACK_ID then
        pos = pos + rot * Vector3f.new(cfg.loopback_side, 0, cfg.loopback_ahead)
        if cfg.loopback_face then rot = rot * Quaternion.new(0, 0, 1, 0) end -- turned round to face you
    end
    pup:apply(pos, rot, a, b, f)
    pup:update_flashlight(f >= 0.5 and b or a, pos, rot)
    pcall(pup.set_weapon_bones, pup, f >= 0.5 and b or a)
end

-------------------------------------------------------------------------------------------------
-- session
-------------------------------------------------------------------------------------------------
local session = { last_members = "", next_ping = 0, next_send = 0, next_join_poll = 0, status = nil,
    was_in = false, left = false, rj = nil }
ext.session = session
ext.leave_session = function()
    send_ctrl(string.pack("<B", MSG_BYE))
    session.left, session.rj, cfg.last_host = true, nil, ""
    save_cfg()
    if net then net.leave() end
end

-------------------------------------------------------------------------------------------------
-- shared enemies: each enemy is run by the player it is closest to
-------------------------------------------------------------------------------------------------
-- Enemy contexts are identified by their scene GUID (app.ContextID), the same on both PCs.
-- Ownership: the lobby owner is the arbiter. Twice a second it gives every spawned enemy to the
--   nearer player (with a few metres of hysteresis; dead enemies keep their owner) and sends the
--   changes (MSG_ENEMY_OWNERS). An enemy nobody assigned yet belongs to whoever spawned it.
-- Owner: the enemy's AI runs normally, so it hunts, grabs and hurts that player for real. Its state
--   goes to the other player 15 times a second (MSG_ENEMY; the nearest few with their full skeleton).
-- Other player: the same enemy is spawned through its own spawn control, its AI (think, lock-on,
--   out-of-area drivers) is switched off, and it is warped and posed from the owner's data. Damage
--   dealt to it is caught before it lands and sent to the owner. The game's own spawn logic is not
--   allowed to put it away while the owner still has it.
-- Ownership moving to us: the copy's health is set to the last value we were sent and it gets its AI
--   back. Ownership moving away: our enemy becomes a puppet.
-- Each player also reports the enemies it has spawned (MSG_ENEMY_PRESENCE) so the arbiter can hand an
--   enemy to the guest even when the host's copy is gone.
local F_SPAWNED, F_DEAD, F_POSE = 1, 2, 4
local T_NV3 = sdk.find_type_definition("System.Nullable`1<via.vec3>")
local T_NQ = sdk.find_type_definition("System.Nullable`1<via.Quaternion>")
local WARP_SIG = "requestWarp(app.ContextID, System.Nullable`1<via.vec3>, System.Nullable`1<via.Quaternion>)"
local ADD_HP_SIG = "addDamageHitPoint(System.Int32, System.Boolean, System.Boolean)"
local ADD_RHP_SIG = "addDamageReactionHP(System.Int32, System.Boolean, System.Boolean)"
local M_ADD_HP = sdk.find_type_definition("app.HitPoint"):get_method(ADD_HP_SIG)
local M_ADD_RHP = sdk.find_type_definition("app.HitPoint"):get_method(ADD_RHP_SIG)
local TYPE_OUT_OF_AREA = sdk.typeof("app.CharacterOutOfAreaDriver")
local ENEMY_HEAD = "<BHds1s1s1Bfffhhhhi4"
local OWNER_HYSTERESIS = 6.0 -- (mod21, was 3.0) -- metres the other player must be closer by before an enemy changes hands

local foes = {
    active = false,        -- sharing enemies with someone right now
    arbiter = false,       -- we decide who owns what (lobby owner)
    peer_id = nil,         -- primary / test peer id
    chapter_peers = {},    -- pid -> peer for all connected peers in me.chapter
    chapter_key = "",      -- sorted peer ids in chapter_peers
    index = {}, index_t = 0, index_chapter = "",  -- id -> { ctx, kind, ctl, orphan_since }
    owner = {},            -- id -> true: ours, false: theirs, nil: not assigned (ours if spawned here)
    assigned = {},         -- arbiter only: id -> "HOST" or peer_id
    -- sending (enemies we own)
    next_send = 0, seq = 0, skel_sent = {}, joints = {},
    next_presence = 0,
    -- receiving (enemies they own)
    states = {},           -- id -> { snaps, last, kind, flags, hp, chapter, next_spawn, tries, owner_id }
    puppets = {},          -- id -> { e, ctl, go, upd, kind, jmap, j_hip, hp_addr, ctl_addr }
    hp_owner = {},         -- HitPoint address -> enemy id (puppets only)
    ctl_owner = {},        -- spawn control address -> enemy id (puppets only)
    names = {},            -- kind -> joint names sent by the other player
    asked = {},            -- kind -> when we last asked for them
    dmg_out = {},          -- damage caught on puppets, waiting to be sent to the owner ({ to, blob })
    bypass = false,        -- true while we apply damage ourselves
    self_call = false,     -- true while we call a spawn control ourselves
    -- arbiter
    next_arbitrate = 0, next_full_owners = 0,
    presence = {},         -- pid -> { [id] = { pos, dead, t } } enemies each peer has spawned
    dead = {},             -- id -> true: dead in this chapter here
    peer_dead = {},        -- id -> true: partner reported dead in this chapter
    peer_killed = {},      -- id -> true: peer_dead enemy already killed here
    peer_kill_t = {},      -- id -> next retry time
    peer_kill_tries = {},  -- id -> retry count
    dead_sent_peers = {},  -- pid -> true: peers we sent our dead list to in this chapter
    next_dead_scan = 0,
    -- kind -> true: run by one player for the whole fight (see owner_decision). Picked from the chapter
    -- sweep (one of its kind in a chapter) and their own types: B700 (battle area), C100 (Marie / phase
    -- driver), B800 (stalker), C510 (car throws, parries), C900 (slams, with C901 adds), D100 (rocket
    -- launcher, sandstorm, phases), D110 (weak points, battle cycles), B052 (blood-fog core), C610 (phase attacks)
    bosses = { cp_B700 = true, cp_C100 = true, cp_B800 = true, cp_C510 = true, cp_C900 = true, cp_D100 = true, cp_D110 = true,
        cp_B052 = true, cp_C610 = true },
    -- (mod55) fought like a boss, but several in a chapter: one player runs it for the whole fight and it's never
    -- hidden or put away for a gap in the stream; far ones still have no copy (unlike bosses)
    elites = { cp_B805 = true },
    stats = { sent = 0, puppets = 0, owned = 0, dmg_sent = 0, dmg_applied = 0, handovers = 0 },
    -- (modified build) a partner's enemy gets a copy here only within FAR_IN m of our player and loses it
    -- past FAR_OUT m (see enemies_tick)
    FAR_IN = 35.0, FAR_OUT = 45.0,
    -- one-PC test (dev bridge only): with the self test on, enemy `src` (ours) is sent through the
    -- loopback and what arrives drives enemy `dst` (theirs), so dst copies src 150 ms late; hits on dst
    -- land on src. { src = id, dst = id, offset = Vector3f? }
    test = nil,
}

foes.big = function(kind) return foes.bosses[kind or ""] == true or foes.elites[kind or ""] == true end
-- (mod55) a cutscene here (and 2 s after): the story has the enemies. No copy is made, moved, hidden, spawned or
-- put away and none changes hands: the boss of 351700 was handed over twice while it played.
foes.scene_hold = function()
    if in_cutscene and in_cutscene() then foes.scene_t = now() end
    -- one the story has asked for and that is still getting its actors ready (20 s at most, see cut.watch_stuck)
    if ext.cut and ext.cut.asked then foes.scene_t = now() end
    return now() - (foes.scene_t or -100) < 2
end

local function nullable_vec3(v)
    local n = ValueType.new(T_NV3)
    n:write_byte(0, 1)
    n:write_float(16, v.x); n:write_float(20, v.y); n:write_float(24, v.z)
    return n
end

local function nullable_quat(q)
    local n = ValueType.new(T_NQ)
    n:write_byte(0, 1)
    n:write_float(16, q.x); n:write_float(20, q.y); n:write_float(24, q.z); n:write_float(28, q.w)
    return n
end

local function int32(v)
    v = v & 0xFFFFFFFF
    return v >= 0x80000000 and v - 0x100000000 or v
end

local function character_manager()
    return sdk.get_managed_singleton("app.CharacterManager")
end

local function refresh_index(t_now)
    if t_now < foes.index_t and foes.index_chapter == me.chapter then return end
    foes.index_t, foes.index_chapter = t_now + 2, me.chapter
    local cm = character_manager()
    local list = cm and cm:call("get_EnemyContextList")
    if list == nil then return end
    local old, idx = foes.index, {}
    for i = 0, list:call("get_Count") - 1 do
        local ctx = list:call("get_Item", i)
        local ok, id = pcall(function() return ctx:call("get_ID"):call("ToString") end)
        if ok and id then
            local e = old[id]
            if e == nil or e.ctx:get_address() ~= ctx:get_address() then
                local okk, kind = pcall(function() return ctx:call("get_KindID"):call("ToString") end)
                e = { ctx = ctx, kind = okk and kind or "?" }
            end
            idx[id] = e
        end
    end
    foes.index = idx
end

-- A spawn control loads with its area (a boss's with its arena), often after the enemy's context is
-- indexed: a miss is looked up again a second later, a hit every 5 s (the area may have unloaded).
local function spawn_control(e)
    local t = now()
    if t >= (e.ctl_t or 0) then
        local sd = character_manager():call("getSpawnDataRef", e.ctx:call("get_ID"))
        e.ctl = sd and sd:call("get_SpawnControl") or nil
        e.ctl_t = t + (e.ctl and 5 or 1)
    end
    return e.ctl
end

-- Our own calls on a spawn control (the suspend guard below lets these through).
local function ctl_request(ctl, method)
    local b = method ~= "requestSpawn" and method ~= "requestResume" and foes.big_ctl[ctl:get_address()]
    if b then foes.up[b] = nil end -- (mod59) put away by us: not the story's doing
    foes.self_call = true
    local ok = pcall(ctl.call, ctl, method)
    foes.self_call = false
    return ok
end

-- (mod44) everything that hurts, kills, spawns or puts away an enemy runs inside the game's GUI update, as
-- the other changes to the world do (see ext.jobs). It ran from REFramework's UpdateBehavior callback: a
-- partner's killing hit on an armed zombie (Cp_B000) made it drop its weapon right there, and the game
-- crashed freeing the weapon's data (addDamageHitPoint -> onDead -> dropWeapon, then the lock-on scan;
-- 2026-12-20 and 2026-12-21, the same stack twice). key: a job of the same key still waiting is replaced.
foes.todo, foes.todo_key = {}, {}
foes.defer = function(key, id, e, fn)
    local job = key and foes.todo_key[key]
    if job then
        job.e, job.fn = e, fn
        return
    end
    if #foes.todo >= 2048 then return end
    job = { key = key, id = id, e = e, fn = fn }
    foes.todo[#foes.todo + 1] = job
    if key then foes.todo_key[key] = job end
end
ext.foes_gui = function()
    if #foes.todo == 0 then return end
    local jobs = foes.todo
    foes.todo, foes.todo_key = {}, {}
    if not foes.active or me.go == nil then return end
    for _, j in ipairs(jobs) do
        -- only while it's still the same enemy (a load or a new context in between: dropped)
        if foes.index[j.id] == j.e then
            local ok, err = pcall(j.fn)
            if not ok then ext.fault("enemy error", err) end
        end
    end
end

local function set_ai(upd, go, on)
    for _, getter in ipairs({ "get_ThinkDriver", "get_LockOnTargetDriver",
        "get_TurnDriver", "get_EvaluateNarrowAreaDriver", "get_LookbackDriver" }) do
        local ok, d = pcall(upd.call, upd, getter)
        if ok and d then pcall(d.call, d, "set_IsEnable", on) end
    end
    if not on then pcall(upd.call, upd, "set_DoorCandidate", nil) end
    -- (mod28: back to the original) a copy's out-of-area driver is off again: mod2 left it on, the game put
    -- copies to sleep (invisible, frozen), and one handed to the partner was asleep there, counted as gone
    -- and handed back every few seconds. Copies past FAR_OUT m are put away by the mod instead.
    local oa = go:call("getComponent(System.Type)", TYPE_OUT_OF_AREA)
    if oa then oa:call("set_IsEnable", on) end
end

local function release_puppet(id, restore_ai)
    local pup = foes.puppets[id]
    if pup == nil then return end
    if pup.hp_addr ~= 0 then foes.hp_owner[pup.hp_addr] = nil end
    if pup.ctl_addr ~= 0 then foes.ctl_owner[pup.ctl_addr] = nil end
    if restore_ai then
        pcall(set_ai, pup.upd, pup.go, true)
        -- (mod37) and drawn: a copy hidden for a gap in the stream got its AI back invisible when it came
        -- to us (the invisible zombies that hit you)
        pcall(pup.go.call, pup.go, "set_DrawSelf", true)
        if pup.slept then pcall(pup.go.call, pup.go, "set_UpdateSelf", true) end -- (mod55) put to sleep by us
        if foes.hidden then foes.hidden[id] = nil end
    else
        -- (mod39) left with its AI off and maybe hidden: put right if it ever comes to us
        foes.hidden = foes.hidden or {}
        foes.hidden[id] = true
    end
    foes.puppets[id] = nil
end

-- scene_alive = false after a load screen: the objects may be gone, so only forget them.
enemies_reset = function(scene_alive)
    pcall(foes.dead_store) -- (mod39) the last 5 s of the partner's kills, before the list is cleared
    -- (mod41) copies we let go hidden / without AI get both back when the sharing ends with the scene up
    -- (the partner leaving): forgotten, they were invisible zombies in our game for good
    if scene_alive and foes.hidden then
        for id in pairs(foes.hidden) do
            local e = foes.index[id]
            if e and not foes.puppets[id] then pcall(foes.unhide, id, e) end
        end
    end
    for id in pairs(foes.puppets) do
        if scene_alive then release_puppet(id, true) end
    end
    foes.puppets, foes.hp_owner, foes.ctl_owner, foes.states, foes.joints = {}, {}, {}, {}, {}
    foes.index, foes.index_t, foes.skel_sent, foes.owner, foes.assigned, foes.presence = {}, 0, {}, {}, {}, {}
    foes.dead, foes.peer_dead, foes.peer_killed = {}, {}, {}
    foes.dead_loaded, foes.dead_sig = nil, nil -- (mod31) reloaded from the file for the chapter
    foes.peer_kill_t, foes.peer_kill_tries, foes.dead_sent_peers, foes.next_dead_scan = {}, {}, {}, 0
    foes.handed, foes.own_ctl, foes.hidden = {}, {}, {} -- (mod37, mod39)
    foes.away, foes.away_gone, foes.forced, foes.big_ctl = {}, {}, {}, {} -- (mod58)
    foes.up, foes.refused = {}, {} -- (mod59)
    foes.todo, foes.todo_key = {}, {} -- (mod44)
end

-- Only after the spawn has completed with its AI on: turning AI off earlier leaves it asleep.
-- wake: the owner's copy is up. A boss spawns asleep and waits for its entrance; when the owner's
-- game has it up and ours doesn't yet (its story a step behind), ours is woken and becomes a puppet.
-- (modified build) the owner's enemy is within FAR_IN m of our player
foes.near_me = function(id, dist)
    local st = foes.states[id]
    local s = st and st.snaps and st.snaps[#st.snaps]
    local ok, my = pcall(function() return me.go and me.go:call("get_Transform"):call("get_Position") end)
    if not (ok and my and s and s.pos) then return false end
    return (s.pos - my):length() < (dist or foes.FAR_IN)
end

local function puppetize(id, e, wake)
    local ctl = spawn_control(e)
    local go = ctl and ctl:call("getSpawnInstance")
    if ctl and (go == nil or not ctl:call("get_HasCompletedSpawn")) then return end
    -- (mod39) no spawn control here (a wave / script spawn, or its area's data not indexed yet): its own
    -- object. It was never made a copy: our game ran its AI too, a second zombie hunting us here.
    if go == nil then
        local okg, g = pcall(e.ctx.call, e.ctx, "get_GameObject")
        go = okg and g or nil
        if go == nil then return end
    end
    if not go:call("get_UpdateSelf") then
        if not foes.big(e.kind) then pcall(go.call, go, "set_DrawSelf", false) end -- (mod55)
        foes.hidden = foes.hidden or {}
        foes.hidden[id] = true -- (mod39) shown again if it comes to us
        foes.was_copy = foes.was_copy or {}
        foes.was_copy[id] = true
        -- (modified build) woken only near our player (its area loaded here); far, it waits asleep
        if wake then go:call("set_UpdateSelf", true) end -- (mod28: original)
        return
    end
    local upd = e.ctx:call("get_CharacterUpdaterBase")
    if upd == nil then return end
    set_ai(upd, go, false)
    local st = foes.states[id]
    local s = st and st.snaps and st.snaps[#st.snaps]
    if s and s.pos then
        local cm = character_manager()
        if cm then pcall(cm.call, cm, WARP_SIG, e.ctx:call("get_ID"), nullable_vec3(s.pos), nullable_quat(s.rot)) end
    elseif not foes.big(e.kind) then
        pcall(go.call, go, "set_DrawSelf", false)
    end
    local hp = e.ctx:call("get_HitPoint")
    local pup = { e = e, ctl = ctl, go = go, upd = upd, kind = e.kind, hp_addr = addr(hp), ctl_addr = addr(ctl) }
    foes.puppets[id] = pup
    foes.was_copy = foes.was_copy or {}
    foes.was_copy[id] = true
    if pup.hp_addr ~= 0 then foes.hp_owner[pup.hp_addr] = id end
    if pup.ctl_addr ~= 0 then foes.ctl_owner[pup.ctl_addr] = id end
end

-- Damage the host of the damage message gets applied without being forwarded again.
-- Not during a cutscene here or in the 5 s after one: an enemy that played in it (Chap3_10's doctor,
-- Cp_B000) is still being taken out of the scene, and the partner's kill made it drop its weapon into
-- a mesh whose scene actors were gone (c0000005 in MeshController, stand 2026-12-09). Kills try again.
ext.cutscene_near = function()
    if in_cutscene == nil then return false end
    if in_cutscene() then
        ext.cut_real_last = now()
        return true
    end
    -- (mod20) any timeline event playing (an in-game scene the game doesn't call a cutscene: its actors are
    -- enemies too), or our player held by the game: no kill or damage from the partner then. A zombie killed
    -- in the middle of one dropped its weapon out of the scene's actor list and the game crashed / the
    -- scene froze (Chap3_02, 2026-12-20, c0000005 in TimelineEventActorItem list after Cp_B000 onDead).
    local t = now()
    if t ~= (ext.ev_cache_t or -1) then
        ext.ev_cache_t = t
        local busy = false
        pcall(function()
            local m = sdk.get_managed_singleton("app.TimelineEventMediator")
            local list = m and m:get_field("_ActiveEvents")
            busy = list ~= nil and (list:call("get_Count") or 0) > 0
        end)
        if not busy and ext.player_busy then
            local okb, b = pcall(ext.player_busy)
            busy = okb and b == true
        end
        -- held at most 60 s in a row: an event that never ends (ambient) mustn't keep the partner's kills
        -- out for good (the zombie they killed stayed alive here, the old desync)
        if busy then
            ext.ev_since = ext.ev_since or t
            if t - ext.ev_since > 60 then busy = false end
        else
            ext.ev_since = nil
        end
        ext.ev_cache_v = busy
        if busy then ext.cut_last = t end
    end
    if ext.ev_cache_v then return true end
    return now() - (ext.cut_last or -100) < 5
end

local function apply_damage(e, which, dmg, b1, b2)
    -- (mod24) only a real cutscene holds a partner's hit (it is not queued: held, it's lost). Any event or
    -- a busy player (grabbed!) threw the partner's shots away: the zombie lived here, died there.
    if (in_cutscene and in_cutscene()) or now() - (ext.cut_real_last or -100) < 5 then
        foes.stats.dmg_held = (foes.stats.dmg_held or 0) + 1
        return false
    end
    local hp = e.ctx:call("get_HitPoint")
    if hp == nil then return end
    foes.bypass = true
    pcall(function() hp:call(which == 0 and ADD_HP_SIG or ADD_RHP_SIG, dmg, b1, b2) end)
    foes.bypass = false
end

-- The enemy comes to us: it keeps the health it had on the other side and gets its AI back.
local function take_over(id)
    local pup = foes.puppets[id]
    local st = foes.states[id]
    local e = foes.index[id]
    -- handed to us already dead in the owner's game: it must die here, not get its AI back and hunt us
    -- (the states entry with F_DEAD is dropped below, so the kill goes through peer_dead)
    if st and (st.flags or 0) & F_DEAD ~= 0 then foes.peer_dead[id] = true end
    if e and st and st.hp and st.hp > 0 then -- (mod39) 0 = the owner couldn't read it; a death comes as F_DEAD
        local want = st.hp
        foes.defer(nil, id, e, function() -- (mod44)
            local hp = e.ctx:call("get_HitPoint")
            local cur = hp and hp:call("get_CurrentHitPoint") or 0
            if cur > want then apply_damage(e, 0, cur - want, false, false) end
        end)
    end
    if pup then release_puppet(id, true) end
    foes.states[id] = nil
    foes.stats.handovers = foes.stats.handovers + 1
    -- (mod37) an enemy handed to us alive: our game didn't spawn it on its own (it copied the partner's),
    -- so it saw it out of its area and put it away / to sleep a few seconds later, by our player: gone
    -- here, handed back, copied, handed over again (the "guest gone" swaps in the log, every few seconds)
    -- (the guest only: the host's world is the one the enemies come from)
    if e and (not foes.arbiter or foes.big(e.kind)) and (pup ~= nil or st ~= nil) and not (st and (st.flags or 0) & F_DEAD ~= 0) and not foes.peer_dead[id] then
        foes.handed = foes.handed or {}
        foes.own_ctl = foes.own_ctl or {}
        local old = foes.handed[id]
        if old and old.ctl_addr ~= 0 then foes.own_ctl[old.ctl_addr] = nil end
        local okc, ctl = pcall(spawn_control, e)
        local a = okc and addr(ctl) or 0
        foes.handed[id] = { t = now(), ctl_addr = a }
        if a ~= 0 then foes.own_ctl[a] = id end
        pcall(foes.handed_check, id, foes.handed[id])
    end
end

-- (mod39) an enemy of ours that was a copy once (AI off, maybe hidden, without a puppet entry): its AI
-- back and drawn. The copy put away / put to sleep and resumed by the game as ours ran invisible.
foes.unhide = function(id, e)
    if not (foes.hidden and foes.hidden[id]) then return end
    foes.hidden[id] = nil
    pcall(function()
        local go = e.ctx:call("get_GameObject")
        local upd = e.ctx:call("get_CharacterUpdaterBase")
        if upd and go then set_ai(upd, go, true) end
        if go then go:call("set_DrawSelf", true) end
        if go and e.slept then go:call("set_UpdateSelf", true) end -- (mod55)
        e.slept = nil
    end)
end

-- (mod55) an enemy near our player that is awake and not drawn: ours that was a copy once is shown (its AI hunts
-- us), a copy let go hidden is put to sleep. One we never touched is only written down: the game may want it so.
foes.see_check = function(id, e, t)
    local go = e.ctx:call("get_GameObject")
    if go == nil or foes.puppets[id] or e.ctx:call("get_IsDead") or go:call("get_DrawSelf") or not go:call("get_UpdateSelf") then
        e.unseen = nil
        return
    end
    local d = foes.dist_me(e)
    if d == nil or d > 40 then e.unseen = nil return end
    e.unseen = e.unseen or t
    if t - e.unseen < 2 then return end
    if foes.owner[id] == false then
        go:call("set_UpdateSelf", false)
        foes.hidden = foes.hidden or {}
        foes.hidden[id], e.slept = true, true
        ext.dbg("enemy %s %s: hidden copy %.0f m from us put to sleep", id:sub(1, 8), tostring(e.kind), d)
    elseif foes.was_copy and foes.was_copy[id] then
        go:call("set_DrawSelf", true)
        local upd = e.ctx:call("get_CharacterUpdaterBase")
        if upd then set_ai(upd, go, true) end
        ext.dbg("enemy %s %s: ours and invisible %.0f m from us: shown", id:sub(1, 8), tostring(e.kind), d)
    elseif not e.unseen_told then
        e.unseen_told = true
        ext.dbg("enemy %s %s: awake and not drawn %.0f m from us, not our doing", id:sub(1, 8), tostring(e.kind), d)
    end
end

-- (mod37) our player's distance to an enemy of ours, nil if unknown
foes.dist_me = function(e)
    local ok, d = pcall(function()
        local go = e.ctx:call("get_GameObject")
        return (go:call("get_Transform"):call("get_Position") - me.go:call("get_Transform"):call("get_Position")):length()
    end)
    return ok and d or nil
end

-- (mod37) a handed enemy within 30 m of our player is kept up and awake (its out-of-area driver off):
-- our area is loaded there. Past 45 m the game has its say again.
foes.handed_check = function(id, h)
    local e = foes.index[id]
    if e == nil or foes.owner[id] ~= true or not e.ctx:call("get_IsSpawn") or e.ctx:call("get_IsDead") then
        h.near = false
        return
    end
    local d = foes.dist_me(e)
    if d == nil then return end
    local go = e.ctx:call("get_GameObject")
    local oa = go and go:call("getComponent(System.Type)", TYPE_OUT_OF_AREA)
    -- same floor only (straight-line 30 m reached through floors), and not around a scene
    local okdy, dy = pcall(function()
        return math.abs(go:call("get_Transform"):call("get_Position").y - me.go:call("get_Transform"):call("get_Position").y)
    end)
    if not okdy or dy > 4 or ext.cutscene_near() then
        h.near = false
        return
    end
    if d < 30 then
        h.near = true
        if oa then oa:call("set_IsEnable", false) h.oa_off = true end
        -- woken only in the first 15 s after the hand-over (put to sleep later, the game had its reasons)
        if go and now() - h.t < 15 and not go:call("get_UpdateSelf") then
            go:call("set_UpdateSelf", true)
            if not h.woke_logged then
                h.woke_logged = true
                ext.dbg("enemy %s handed to us: woken (our game had put it to sleep %.0f m from us)", id:sub(1, 8), d)
            end
        end
    elseif d > 45 then
        h.near = false
        if oa and h.oa_off then oa:call("set_IsEnable", true) h.oa_off = false end
    end
end

foes.handed_tick = function(t_now)
    if t_now < (foes.handed_t or 0) or foes.handed == nil or me.go == nil then return end
    foes.handed_t = t_now + 0.5
    for id, h in pairs(foes.handed) do
        if foes.owner[id] ~= true or foes.index[id] == nil or t_now - h.t > 1800 then
            if h.ctl_addr ~= 0 and foes.own_ctl then foes.own_ctl[h.ctl_addr] = nil end
            local e = foes.index[id]
            if h.oa_off and e and foes.owner[id] == true then
                pcall(function()
                    local oa = e.ctx:call("get_GameObject"):call("getComponent(System.Type)", TYPE_OUT_OF_AREA)
                    if oa then oa:call("set_IsEnable", true) end
                end)
            end
            foes.handed[id] = nil
        else
            pcall(foes.handed_check, id, h)
        end
    end
end

local function set_owner(id, mine)
    if foes.owner[id] == mine then return end
    foes.owner[id] = mine
    if mine then take_over(id) end
    if not mine and foes.handed and foes.handed[id] then -- (mod37)
        local h = foes.handed[id]
        if h.ctl_addr ~= 0 and foes.own_ctl then foes.own_ctl[h.ctl_addr] = nil end
        foes.handed[id] = nil
    end
    -- becoming theirs: enemies_tick turns our copy into a puppet
end

-- sending the enemies we own --------------------------------------------------------------------

local function enemy_joints(go, kind)
    local a = go:get_address()
    local j = foes.joints[a]
    -- (modified build) kept 2 s at most: a freed enemy's address reused by a new one handed back its old joints
    if j and now() < (j.t or 0) then return j end
    local js = go:call("get_Transform"):call("get_Joints")
    local list = js and elements(js)
    if list == nil then return nil end
    -- the joint count travels as a byte; big creatures send their first 255 (the body, not the fingers)
    if #list > 255 then list = { table.unpack(list, 1, 255) } end
    j = { list = list, names = {}, kind = kind, t = now() + 2 }
    for i, x in ipairs(j.list) do
        j.names[i] = x:call("get_Name")
        if j.names[i] == "Hip" then j.hip = x end
    end
    foes.joints[a] = j
    return j
end

local function send_skeleton(kind, names, to)
    local t = { string.pack("<Bs1B", MSG_ENEMY_SKEL, kind, #names) }
    for _, n in ipairs(names) do t[#t + 1] = string.pack("<s1", n) end
    send_ctrl(table.concat(t), to)
end

local function peer_position()
    local best, best_p
    local my = me.go and me.go:call("get_Transform"):call("get_Position")
    for _, p in pairs(foes.chapter_peers) do
        local s = #p.snaps > 0 and p.snaps[#p.snaps]
        if s then
            local d = my and (s.pos - my):length() or 0
            if best_p == nil or d < best then best, best_p = d, p end
        end
    end
    if best_p == nil then best_p = foes.peer_id and peers[foes.peer_id] end
    return best_p and #best_p.snaps > 0 and best_p.snaps[#best_p.snaps].pos or nil, best_p
end

local function send_owned(t_now)
    if t_now < foes.next_send then return end
    foes.next_send = t_now + 1 / math.max(1, cfg.enemy_hz)
    local live = {}
    for id, e in pairs(foes.index) do
        local ours = foes.test == nil and foes.owner[id] ~= false or (foes.test and id == foes.test.src)
        local ok_sp, is_sp = pcall(e.ctx.call, e.ctx, "get_IsSpawn")
        if ours and ok_sp and is_sp then
            local ok_g, go = pcall(e.ctx.call, e.ctx, "get_GameObject")
            local ok_p, pos = pcall(function() return go and go:call("get_Transform"):call("get_Position") end)
            if ok_g and go and ok_p and pos then
                local d = 1e9
                for _, p in pairs(foes.chapter_peers) do
                    local s = #p.snaps > 0 and p.snaps[#p.snaps]
                    if s then d = math.min(d, (pos - s.pos):length()) end
                end
                if d == 1e9 then d = 0 end
                local boss = foes.big(e.kind)
                live[#live + 1] = { id = id, e = e, go = go, pos = pos, d = boss and -1000 or d, boss = boss }
            end
        end
    end
    table.sort(live, function(a, b) return a.d < b.d end)
    foes.stats.owned = #live
    local non_boss = 0
    for _, x in ipairs(live) do
        if not x.boss then non_boss = non_boss + 1 end
        local ok_r, rot = pcall(function() return x.go:call("get_Transform"):call("get_Rotation") end)
        local ok_h, hp = pcall(x.e.ctx.call, x.e.ctx, "get_HitPoint")
        local ok_d, dead = pcall(x.e.ctx.call, x.e.ctx, "get_IsDead")
        if ok_r and rot then
            local flags = F_SPAWNED | ((ok_d and dead) and F_DEAD or 0)
            local want_pose = x.boss or non_boss <= cfg.enemy_posed
            local jt = want_pose and enemy_joints(x.go, x.e.kind) or nil
            if jt then flags = flags | F_POSE end
            local q = {}
            pack_quat(rot, q)
            local msg = string.pack(ENEMY_HEAD, MSG_ENEMY, foes.seq, t_now, me.chapter, x.id, x.e.kind, flags,
                x.pos.x, x.pos.y, x.pos.z, q[1], q[2], q[3], q[4], (ok_h and hp and hp:call("get_CurrentHitPoint")) or 0)
            if jt then
                local ok_hlp, hip = pcall(function() return jt.hip and jt.hip:call("get_LocalPosition") end)
                hip = (ok_hlp and hip) or Vector3f.new(0, 0, 0)
                local jq = {}
                local ok_jq = pcall(function()
                    for _, j in ipairs(jt.list) do pack_quat(j:call("get_LocalRotation"), jq) end
                end)
                if ok_jq and #jq > 0 then
                    msg = msg .. string.pack("<fffB", hip.x, hip.y, hip.z, #jt.list)
                        .. string.pack("<" .. string.rep("h", #jq), table.unpack(jq))
                end
            end
            if foes.test then
                if jt and not (foes.skel_sent[foes.peer_id] and foes.skel_sent[foes.peer_id][x.e.kind]) then
                    foes.skel_sent[foes.peer_id] = foes.skel_sent[foes.peer_id] or {}
                    foes.skel_sent[foes.peer_id][x.e.kind] = true
                    send_skeleton(x.e.kind, jt.names, foes.peer_id)
                end
                local n = net.send(msg, false, CH_ENEMY, foes.peer_id)
                stats.tx, stats.tx_bytes = stats.tx + n, stats.tx_bytes + #msg * n
            else
                for pid in pairs(foes.chapter_peers) do
                    if jt and not (foes.skel_sent[pid] and foes.skel_sent[pid][x.e.kind]) then
                        foes.skel_sent[pid] = foes.skel_sent[pid] or {}
                        foes.skel_sent[pid][x.e.kind] = true
                        send_skeleton(x.e.kind, jt.names, pid)
                    end
                    local n = net.send(msg, false, CH_ENEMY, pid)
                    stats.tx, stats.tx_bytes = stats.tx + n, stats.tx_bytes + #msg * n
                end
            end
        end
    end
    foes.seq = (foes.seq + 1) % 65536
end

-- The non-arbiter tells the arbiter which enemies it has spawned and where (puppets included).
local function send_presence(t_now)
    if t_now < foes.next_presence then return end
    foes.next_presence = t_now + 0.5
    local t = {}
    local n = 0
    -- (mod37) the nearest first, and up to 120 (64 picked in table order: with more spawned, a different
    -- set went each time and the arbiter saw ours come and go)
    local ok_my, my = pcall(function() return me.go and me.go:call("get_Transform"):call("get_Position") end)
    local list = {}
    for id, e in pairs(foes.index) do
        local ok_sp, is_sp = pcall(e.ctx.call, e.ctx, "get_IsSpawn")
        if ok_sp and is_sp then
            local ok_p, p = pcall(function()
                local go = e.ctx:call("get_GameObject")
                return go and go:call("get_Transform"):call("get_Position")
            end)
            if ok_p and p then
                local ok_d, dead = pcall(e.ctx.call, e.ctx, "get_IsDead")
                local d = (ok_my and my) and (p - my):length() or 0
                if foes.owner[id] == true then d = d - 1000 end -- ours first: the arbiter must see we still have them
                list[#list + 1] = { id = id, p = p, dead = ok_d and dead, d = d }
            end
        end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    for _, x in ipairs(list) do
        if n >= 120 then break end
        t[#t + 1] = string.pack("<s1fffB", x.id, x.p.x, x.p.y, x.p.z, x.dead and 1 or 0)
        n = n + 1
    end
    local hp_id = session.status and session.status.owner
    local hp = hp_id and hp_id ~= "" and foes.chapter_peers[hp_id]
    if hp then
        send_ctrl(string.pack("<Bs1B", MSG_ENEMY_PRESENCE, me.chapter, n) .. table.concat(t), hp_id)
    end
end

-- arbiter ----------------------------------------------------------------------------------------

local function send_owners(changes, to)
    if #changes == 0 then return end
    local t = { string.pack("<BH", MSG_ENEMY_OWNERS, #changes) }
    for _, c in ipairs(changes) do t[#t + 1] = string.pack("<s1B", c[1], c[2] and 1 or 0) end
    send_ctrl(table.concat(t), to or foes.peer_id)
end

-- (mod58) A boss the host's own story puts away is away for everyone. It comes and goes by the story (cp_B700 in
-- Chap4_10): the host's game put it away, 3 s later it counted as "gone at the host" and was given to the guest, whose
-- game was told to keep it up; from then on neither game could put it away and the mission stood still at that step
-- (4098492677 at 330, 2026-12-22). It's the story within 40 m of the host, or (mod59) over 150 m from everybody: that
-- same boss was moved 1527 m away first and put away there. In between, an area may have gone off behind the host.
foes.away, foes.away_gone, foes.forced, foes.big_ctl, foes.up, foes.refused = {}, {}, {}, {}, {}, {}
foes.story_place = function(pos)
    local okm, my = pcall(function() return me.go:call("get_Transform"):call("get_Position") end)
    if not okm or my == nil or pos == nil then return false end
    local d = (pos - my):length()
    -- (mod62) near us it's the story only right after a story step (every real one came within 5 s of one). Without it
    -- the game's own area rules did it, and the boss was taken from both players (cp_B700, 2026-12-23 14:39:26, 160 s
    -- after the last step)
    if d < 40 then return now() - (ext.step_t or -100) < 8 end
    for _, p in pairs(foes.chapter_peers) do
        local s = p.snaps and #p.snaps > 0 and p.snaps[#p.snaps]
        if s then d = math.min(d, (pos - s.pos):length()) end
    end
    return d > 150
end
-- (mod59) one our game has up only because we made it (the partner's was first): in its first 30 s its own rules may
-- not want it yet. Asked for later than that, and never before, it's the story.
foes.story_boss = function(id, e)
    if not foes.bosses[e.kind or ""] or foes.dead[id] or foes.peer_dead[id] then return false end
    local f = foes.forced[id]
    -- (mod62) refused early on, it still goes when a story step has just asked for it
    return f == nil or (now() - f > 30 and (not foes.refused[id] or now() - (ext.step_t or -100) < 8))
end
foes.story_away = function(id, e)
    foes.away[id], foes.away_gone[id], foes.up[id] = now(), nil, nil
    foes.away_told = foes.away_told or {}
    foes.away_told[id] = now()
    ext.dbg("enemy %s %s: the host's story puts it away, for everyone", id:sub(1, 8), tostring(e.kind))
    foes.assigned[id] = "HOST"
    foes.assigned_t = foes.assigned_t or {}
    foes.assigned_t[id] = now()
    foes.next_full_owners = 0
    send_ctrl(string.pack("<Bs1s1", MSG.AWAY, me.chapter, id))
end
-- a guest: told so
ext.foes_away = function(from, data)
    local st = session.status
    if foes.arbiter or not (st and from == st.owner) then return end
    local _, chapter, id = string.unpack("<Bs1s1", data)
    if chapter ~= me.chapter then return end
    foes.away[id] = now()
    foes.away_n = foes.away_n or {}
    foes.away_n[id] = 0
end

-- Multi-player owner decision across 1..4 candidates ({ id, dist, here, down }).
foes.owner_decision_multi = function(cur_id, dead, boss, cands)
    if #cands <= 1 then return cands[1] and cands[1].id or "HOST" end
    local cur_c
    for _, c in ipairs(cands) do if c.id == cur_id then cur_c = c break end end
    if dead then
        if cur_c and cur_c.here then return cur_id end
        for _, c in ipairs(cands) do if c.here then return c.id end end
        return cur_id or cands[1].id
    end
    local best_up, best_any
    for _, c in ipairs(cands) do
        if c.here then
            if best_any == nil or c.dist < best_any.dist then best_any = c end
            if not c.down and (best_up == nil or c.dist < best_up.dist) then best_up = c end
        end
    end
    local pool_best = best_up or best_any
    if pool_best == nil then return cur_id or cands[1].id end
    if boss and cur_c ~= nil then
        if cur_c.here and not cur_c.down then
            if cur_c.dist > 20 and best_up and best_up.dist < 8 then return best_up.id end
            return cur_id
        end
        return pool_best.id
    end
    if cur_c and cur_c.here and not cur_c.down then
        if best_up and best_up.id ~= cur_id and best_up.dist + OWNER_HYSTERESIS < cur_c.dist then
            return best_up.id
        end
        return cur_id
    end
    return pool_best.id
end

-- Who should run an enemy (true = the arbiter, false = the other player). cur: current owner or nil.
-- An enemy goes for the player whose game runs it. One player down and the other not (me_down /
-- peer_down: the arbiter's player, the other one): the one standing runs it, or it would stay over a
-- player it can't hurt while the other fights it untouched.
-- boss: otherwise it keeps its owner for the whole fight (a handover restarts its AI, which breaks its
-- phases); it moves when the owner's copy is gone (here / there: spawned on the arbiter's / other
-- side), or when its owner has left it (BOSS_LEFT m off) with the other player at it (BOSS_NEAR m).
-- Pure, so tools/test_owner_decision.lua can check it outside the game.
local function owner_decision(cur, together, dead, dme, dpeer, boss, here, there, me_down, peer_down)
    if not together then return true end
    if dead then
        if cur == nil then return true end
        return cur
    end
    -- (only to a game that has it spawned: given to the other player's game without one, nobody ran
    -- a boss whose arena wasn't loaded there)
    if me_down and not peer_down and there then return false end
    if peer_down and not me_down and here then return true end
    if boss and cur ~= nil then
        if cur and not here and there then return false end
        if not cur and here and not there then return true end
        if cur and dme > 20 and dpeer < 8 then return false end -- BOSS_LEFT, BOSS_NEAR
        if not cur and dpeer > 20 and dme < 8 then return true end
        return cur
    end
    if cur == nil then return dme <= dpeer end
    if cur and dpeer + OWNER_HYSTERESIS < dme then return false end
    if not cur and dme + OWNER_HYSTERESIS < dpeer then return true end
    return cur
end

-- Every spawned enemy (ours, or reported by any guest in this chapter) goes to whoever is nearer.
local function arbitrate(t_now)
    if t_now < foes.next_arbitrate then return end
    foes.next_arbitrate = t_now + 0.5
    if foes.scene_hold() then return end -- (mod55)
    local ok_my, my = pcall(function() return me.go and me.go:call("get_Transform"):call("get_Position") end)
    if not ok_my or my == nil then return end
    local me_down = me.down == true or me.dead == true
    local plist = {}
    for pid, p in pairs(foes.chapter_peers) do
        local s = #p.snaps > 0 and p.snaps[#p.snaps]
        if s then
            -- (mod55) in a cutscene (60 s at most): the enemies around them don't change hands
            local sc = (p.flags or 0) & FLAG_CUTSCENE ~= 0
            p.scene_from = sc and (p.scene_from or t_now) or nil
            plist[#plist + 1] = { id = pid, pos = s.pos, down = ((p.flags or 0) & (FLAG_DOWN | 1024)) ~= 0,
                scene = sc and t_now - p.scene_from < 60 }
        end
    end
    local per_peer = {}
    for _, pp in ipairs(plist) do per_peer[pp.id] = {} end
    local seen = {}
    local function decide(id, pos, dead, kind, here)
        seen[id] = true
        if foes.away[id] then -- (mod58) 45 s for the guest's game to put it away; still up after that, it's needed there
            -- (mod59: was 20 s, with the guest told only once; the time a guest spends in a cutscene doesn't count)
            for _, pp in ipairs(plist) do
                if pp.scene then foes.away[id] = foes.away[id] + 0.5 break end
            end
            if not here and not dead and t_now - foes.away[id] < 45 then
                if t_now - ((foes.away_told or {})[id] or 0) > 4 then
                    foes.away_told[id] = t_now
                    send_ctrl(string.pack("<Bs1s1", MSG.AWAY, me.chapter, id))
                end
                return
            end
            if here and not foes.away_gone[id] and t_now - foes.away[id] < 10 then return end -- still on its way out
            foes.away[id] = nil
        end
        -- dead in a partner's game (its stream, its presence report or its dead list) counts as dead
        -- here too: judged by our own copy alone, the enemy a guest had just killed was handed to us
        -- (we were nearer) and its AI came back here, so it went on attacking the host
        local st_r = foes.states[id]
        local dead_remote = foes.peer_dead[id] == true or (st_r ~= nil and (st_r.flags or 0) & F_DEAD ~= 0)
        if not dead_remote then
            for _, pm in pairs(foes.presence) do
                local pr = pm[id]
                if pr and pr.dead and t_now - pr.t < 1.5 then dead_remote = true break end
            end
        end
        if dead_remote and not dead then foes.peer_dead[id] = true end
        local dead_flag = dead or foes.dead[id] or dead_remote
        local cur_id = foes.assigned[id]
        if cur_id == nil and foes.owner[id] == true then cur_id = "HOST" end
        local cands = { { id = "HOST", dist = (pos - my):length(), here = here, down = me_down } }
        for _, pp in ipairs(plist) do
            local pr = foes.presence[pp.id] and foes.presence[pp.id][id]
            local there = pr ~= nil and t_now - pr.t < 3 -- (mod21, was 1.5: a late report dropped the owner)
            local epos = there and pr.pos or pos
            cands[#cands + 1] = { id = pp.id, dist = (epos - pp.pos):length(), here = there, down = pp.down }
        end
        local want_id
        -- (mod22) the partner's whole presence report is late (one packet): nothing changes hands. All
        -- of a room's enemies went to the host and back every few seconds.
        local rep_late = false
        for _, pp in ipairs(plist) do
            if cur_id == pp.id and t_now - (foes.presence_t and foes.presence_t[pp.id] or -100) > 3 then rep_late = true end
        end
        -- dead here by our own hand: ours. Dead in a partner's game: its killer keeps it (the
        -- multi decision keeps a dead enemy's owner) and our copy dies through peer_dead
        if dead_flag and here and not dead_remote then
            want_id = "HOST"
        else
            -- (mod37) a new enemy the host's game has starts as the host's: the guest gets it only once it is
            -- OWNER_HYSTERESIS m nearer to the guest. (mod32 gave the host every enemy it had: an enemy's AI
            -- only hunts the player of the game running it, so the guest's zombies walked off to the host.)
            local cur_for = cur_id
            if cur_for == nil and cands[1].here and not cands[1].down then cur_for = "HOST" end
            want_id = foes.owner_decision_multi(cur_for, dead_flag == true, foes.big(kind), cands)
            if cfg.host_runs_all == true and not dead_flag and cands[1].here and not cands[1].down then
                want_id = "HOST"
            end
        end
        -- (mod21) an enemy keeps its owner at least 8 s (unless it died): its owner swapped every 0.5-2 s
        -- (a presence report a moment late made the owner's copy look gone), and each handover hid it
        -- in one game and woke it in the other: invisible zombies, one seen by one player only
        foes.assigned_t = foes.assigned_t or {}
        local cur_ok = false
        for _, c in ipairs(cands) do if c.id == cur_id and c.here and not c.down then cur_ok = true end end
        if want_id ~= cur_id and cur_id ~= nil and not dead_flag and cur_ok
            and (t_now - (foes.assigned_t[id] or -100) < 8 or (rep_late and foes.presence_t ~= nil and t_now - (foes.presence_t[cur_id] or -100) < 10)) then
            want_id = cur_id
        end
        if want_id ~= cur_id and cur_id ~= nil and not dead_flag then -- (mod55)
            for _, pp in ipairs(plist) do
                if pp.scene and (pos - pp.pos):length() < 40 then want_id = cur_id end
            end
        end
        -- (mod37) an enemy the host's game spawned itself was the host's (foes.owner) but never in
        -- foes.assigned, so the guest was never told: had its game spawned it too before the host's
        -- stream came (both loading a room at once, after a load screen), the guest kept it as its own,
        -- with its AI, and each game ignored the other's stream: two different zombies, one per game
        -- (seen by one player only, invisible hits). Every enemy is told to every guest once.
        if foes.assigned[id] == nil and want_id == cur_id and cur_id ~= nil then
            foes.assigned[id] = cur_id
            foes.assigned_t[id] = t_now
            for pid, ch in pairs(per_peer) do ch[#ch + 1] = { id, cur_id == pid } end
            foes.stats.first_told = (foes.stats.first_told or 0) + 1
        end
        if want_id ~= cur_id then
            foes.assigned_t[id] = t_now
            local why = {}
            for _, c in ipairs(cands) do
                why[#why + 1] = string.format("%s %.0fm%s%s", c.id == "HOST" and "host" or "guest", c.dist, c.here and "" or " gone", c.down and " down" or "")
            end
            ext.dbg("enemy %s %s owner %s -> %s%s [%s]", id:sub(1, 8), tostring(kind), tostring(cur_id), tostring(want_id),
                dead_flag and " (dead)" or "", table.concat(why, ", "))
            foes.assigned[id] = want_id
            set_owner(id, want_id == "HOST")
            for pid, ch in pairs(per_peer) do
                ch[#ch + 1] = { id, want_id == pid }
            end
        end
    end
    for id, e in pairs(foes.index) do foes.each("owner", id, function()
        local ok_sp, is_sp = pcall(e.ctx.call, e.ctx, "get_IsSpawn")
        if ok_sp and is_sp and foes.big(e.kind) and t_now >= (e.big_t or 0) then -- (mod58)
            e.big_t = t_now + 5
            local okc, ctl = pcall(spawn_control, e)
            if okc and ctl then foes.big_ctl[ctl:get_address()] = id end
        elseif ok_sp and not is_sp and foes.forced[id] and t_now - foes.forced[id] > 5 then
            foes.forced[id], foes.refused[id] = nil, nil
        end
        -- (mod59) gone without the request we listen to (the game has other ways to put one away): seen by the result
        local up = foes.up[id]
        if ok_sp and not is_sp and up then
            foes.up[id] = nil
            local okd, dd = pcall(e.ctx.call, e.ctx, "get_IsDead")
            if not foes.away[id] and not up.dead and okd and not dd and up.place and foes.story_boss(id, e) then
                pcall(foes.story_away, id, e)
            end
        elseif ok_sp and is_sp and foes.bosses[e.kind or ""] then
            pcall(function()
                local pos = e.ctx:call("get_GameObject"):call("get_Transform"):call("get_Position")
                foes.up[id] = { place = foes.story_place(pos), dead = e.ctx:call("get_IsDead") }
            end)
        end
        if ok_sp and not is_sp and foes.away[id] then foes.away_gone[id] = true end
        if ok_sp and is_sp then
            local ok_g, go = pcall(e.ctx.call, e.ctx, "get_GameObject")
            local ok_p, p = pcall(function() return go and go:call("get_Transform"):call("get_Position") end)
            if ok_g and go and ok_p and p then
                local ok_d, dead = pcall(e.ctx.call, e.ctx, "get_IsDead")
                decide(id, p, ok_d and dead or false, e.kind, true)
            end
        elseif (pcall(e.ctx.call, e.ctx, "get_IsDead") and e.ctx:call("get_IsDead")) or foes.dead[id] then
            foes.dead[id] = true
            seen[id] = true
            if foes.assigned[id] ~= "HOST" then
                foes.assigned[id] = "HOST"
                set_owner(id, true)
                for pid, ch in pairs(per_peer) do ch[#ch + 1] = { id, false } end
            end
        end
    end) end
    for pid, pmap in pairs(foes.presence) do
        if foes.chapter_peers[pid] then
            for id, pr in pairs(pmap) do
                if not seen[id] and t_now - pr.t < 1.5 then
                    if foes.dead[id] then
                        if foes.assigned[id] ~= "HOST" then
                            foes.assigned[id] = "HOST"
                            set_owner(id, true)
                            for opid, ch in pairs(per_peer) do ch[#ch + 1] = { id, false } end
                        end
                    else
                        decide(id, pr.pos, pr.dead, foes.index[id] and foes.index[id].kind, false)
                    end
                end
            end
        end
    end
    if t_now >= foes.next_full_owners then
        foes.next_full_owners = t_now + 5
        for pid, ch in pairs(per_peer) do
            for i = 1, #ch do ch[i] = nil end
            for id, wid in pairs(foes.assigned) do ch[#ch + 1] = { id, wid == pid } end
        end
    end
    for pid, ch in pairs(per_peer) do
        send_owners(ch, pid)
    end
end

-- receiving --------------------------------------------------------------------------------------

local function read_enemy(data)
    local s = {}
    local _, x, y, z, qx, qy, qz, qw, pos
    _, s.seq, s.t, s.chapter, s.id, s.kind, s.flags, x, y, z, qx, qy, qz, qw, s.hp, pos = string.unpack(ENEMY_HEAD, data)
    s.chapter = ext.alias(from, s.chapter) -- (mod68)
    s.pos, s.rot = Vector3f.new(x, y, z), unpack_quat(qx, qy, qz, qw)
    if s.flags & F_POSE ~= 0 then
        local n
        x, y, z, n, pos = string.unpack("<fffB", data, pos)
        s.hip, s.j = Vector3f.new(x, y, z), {}
        for i = 1, n do
            qx, qy, qz, qw, pos = string.unpack("<hhhh", data, pos)
            s.j[i] = unpack_quat(qx, qy, qz, qw)
        end
    end
    return s
end

enemy_recv = function(from, data, t_now)
    if not foes.active then return end
    if foes.test then
        if from ~= foes.peer_id then return end
    elseif not foes.chapter_peers[from] then
        return
    end
    local ok, s = pcall(read_enemy, data)
    if not ok then return end
    if foes.test then
        if s.id ~= foes.test.src then return end
        s.id = foes.test.dst
    elseif foes.owner[s.id] == true then
        -- ours (a handover is in flight); the arbiter's word stands. But dead in the sender's game: the
        -- arbiter gave it to us before it knew, and dropping this left our copy up and hunting us while
        -- the partner saw it dead. It dies here too (the peer_dead kill in enemies_tick).
        if s.flags & F_DEAD ~= 0 then foes.peer_dead[s.id] = true end
        return
    end
    if foes.owner[s.id] == nil then foes.owner[s.id] = false end
    local st = foes.states[s.id]
    if st == nil then
        st = { snaps = {}, last = 0 }
        foes.states[s.id] = st
    end
    st.last, st.kind, st.flags, st.hp, st.chapter, st.owner_id = t_now, s.kind, s.flags, s.hp, s.chapter, from
    local snaps = st.snaps
    if #snaps > 0 and s.t <= snaps[#snaps].t then return end
    snaps[#snaps + 1] = s
    while #snaps > 8 do table.remove(snaps, 1) end
end

enemy_ctrl = function(from, kind, data)
    if not foes.active then return end
    if foes.test then
        if from ~= foes.peer_id then return end
    elseif not (peers[from] and from ~= LOOPBACK_ID) then
        return
    end
    if kind == MSG_ENEMY_SKEL then
        local _, k, n, pos = string.unpack("<Bs1B", data)
        local names = {}
        for i = 1, n do names[i], pos = string.unpack("<s1", data, pos) end
        foes.names[k] = names
        for _, pup in pairs(foes.puppets) do
            if pup.kind == k then pup.jmap = nil end
        end
    elseif kind == MSG_REQ_ENEMY_SKEL then
        local _, k = string.unpack("<Bs1", data)
        for _, j in pairs(foes.joints) do
            if j.kind == k then return send_skeleton(k, j.names, from) end
        end
        if foes.skel_sent[from] then foes.skel_sent[from][k] = nil end
    elseif kind == MSG_ENEMY_DAMAGE then
        local _, id, which, dmg, b1, b2 = string.unpack("<Bs1Bi4BB", data)
        if foes.test and id == foes.test.dst then id = foes.test.src end
        local e = foes.index[id]
        if e and foes.owner[id] ~= false and e.ctx:call("get_IsSpawn") then
            foes.defer(nil, id, e, function() -- (mod44)
                if not e.ctx:call("get_IsSpawn") then return end
                apply_damage(e, which, dmg, b1 == 1, b2 == 1)
                foes.stats.dmg_applied = foes.stats.dmg_applied + 1
                if me.on_partner_hit then pcall(me.on_partner_hit, e) end
            end)
        elseif foes.owner[id] == false and not foes.test then
            -- (mod38) it changed hands while the hit was on its way: passed on to whoever runs it now
            -- (it was dropped: shots that hit and did nothing)
            local st = foes.states[id]
            -- (mod39) the arbiter knows who it handed it to, the hitter included (owners went first)
            local asg = foes.arbiter and foes.assigned[id]
            local to = (asg and asg ~= "HOST" and asg) or (st and st.owner_id)
            if to and (to ~= from or asg == from) and #foes.dmg_out < 256 then
                foes.dmg_out[#foes.dmg_out + 1] = { to = to, blob = data }
                foes.stats.dmg_passed = (foes.stats.dmg_passed or 0) + 1
            end
        end
    elseif kind == MSG_ENEMY_OWNERS then
        if foes.arbiter or foes.test then return end
        local _, n, pos = string.unpack("<BH", data)
        for _ = 1, n do
            local id, guest
            id, guest, pos = string.unpack("<s1B", data, pos)
            set_owner(id, guest == 1)
        end
    elseif kind == MSG_ENEMY_PRESENCE then
        if not foes.arbiter then return end
        local _, chapter, n, pos = string.unpack("<Bs1B", data)
        if chapter ~= me.chapter then foes.presence[from] = {} return end
        -- (mod22) merged into what we had: an enemy missing from one report keeps its last entry (it
        -- ages out after 3 s) instead of counting as gone at once
        local pmap = foes.presence[from] or {}
        local t = now()
        foes.presence_t = foes.presence_t or {}
        foes.presence_t[from] = t
        for _ = 1, n do
            local id, x, y, z, dead
            id, x, y, z, dead, pos = string.unpack("<s1fffB", data, pos)
            pmap[id] = { pos = Vector3f.new(x, y, z), dead = dead == 1, t = t }
        end
        for id, pr in pairs(pmap) do if t - pr.t > 10 then pmap[id] = nil end end
        foes.presence[from] = pmap
    elseif kind == MSG.ENEMIES_DEAD then
        local _, chapter, n, pos = string.unpack("<Bs1H", data)
        if chapter ~= me.chapter then return end
        for _ = 1, n do
            local id
            id, pos = string.unpack("<s1", data, pos)
            foes.peer_dead[id] = true
        end
    end
end

-- Damage dealt to a puppet goes to its owner instead.
local function forward_damage(which)
    return function(args)
        if foes.bypass or not foes.active then return end
        local id = foes.hp_owner[sdk.to_int64(args[2])]
        if id == nil then return end
        if #foes.dmg_out < 256 then -- (mod38, was 64: a shotgun's pellets on a group went past it)
            local st = foes.states[id]
            foes.dmg_out[#foes.dmg_out + 1] = {
                to = st and st.owner_id or foes.peer_id,
                blob = string.pack("<Bs1Bi4BB", MSG_ENEMY_DAMAGE, id, which,
                    int32(sdk.to_int64(args[3])), sdk.to_int64(args[4]) & 1, sdk.to_int64(args[5]) & 1)
            }
        end
        return sdk.PreHookResult.SKIP_ORIGINAL
    end
end
sdk.hook(M_ADD_HP, forward_damage(0), nil)
sdk.hook(M_ADD_RHP, forward_damage(1), nil)

-- Our own spawn logic puts enemies away by its rules (e.g. a wave spawner every ~10 s, or us being far
-- from the spawn area). While the owner still has the enemy, refuse.
local function guard_suspend(args)
    if foes.self_call or not foes.active then return end
    local bid = foes.arbiter and foes.big_ctl[sdk.to_int64(args[2])] -- (mod58)
    local be = bid and foes.index[bid]
    -- (mod59: that control may be gone and another one live at its address)
    if be and be.ctl and be.ctl:get_address() == sdk.to_int64(args[2]) and foes.bosses[be.kind or ""] then
        if foes.away[bid] then return end
        if foes.story_boss(bid, be) then
            local okp, pos = pcall(function() return be.ctx:call("get_GameObject"):call("get_Transform"):call("get_Position") end)
            if okp and foes.story_place(pos) then
                pcall(foes.story_away, bid, be)
                return
            end
        elseif foes.forced[bid] and now() - foes.forced[bid] <= 30 then
            foes.refused[bid] = true
        end
    end
    if foes.scene_hold() or foes.away[foes.ctl_owner[sdk.to_int64(args[2])] or ""] then return end
    -- (mod62) a boss that's here because the partner's game had it, now ours, alive and by our player: our game's area
    -- rules don't take it away. A story step or a scene does.
    if be and foes.bosses[be.kind or ""] and foes.forced[bid] and foes.owner[bid] == true and not foes.dead[bid]
        and not foes.peer_dead[bid] and be.ctl and be.ctl:get_address() == sdk.to_int64(args[2])
        and now() - (ext.step_t or -100) >= 8 and not ext.cutscene_near() then
        local d = foes.dist_me(be)
        if d and d < 40 then
            if now() - (be.kept_t or -100) > 30 then
                ext.dbg("enemy %s %s: kept up %.0f m from us (our game wanted it put away, no story step)", bid:sub(1, 8), be.kind, d)
            end
            be.kept_t = now()
            return sdk.PreHookResult.SKIP_ORIGINAL
        end
    end
    local id = foes.ctl_owner[sdk.to_int64(args[2])]
    local st = id and foes.states[id]
    local grace = st and foes.big(st.kind) and 5.0 or 1.5
    -- (modified build) only a copy near us is kept up: farther, the game's own suspend (an area going off) goes through
    if st and not st.far and st.flags & F_SPAWNED ~= 0 and now() - st.last < grace
        and not ext.cutscene_near() then -- (mod28: original, less the far copies; mod39: the story takes its actors)
        return sdk.PreHookResult.SKIP_ORIGINAL
    end
    -- (mod37) an enemy handed to us, within 30 m of our player, alive: kept (see take_over). Not around a
    -- cutscene, where the story takes its actors away.
    local oid = id == nil and foes.own_ctl and foes.own_ctl[sdk.to_int64(args[2])]
    local h = oid and foes.handed and foes.handed[oid]
    if h and h.near and foes.owner[oid] == true and not foes.peer_dead[oid] and not ext.cutscene_near() then
        if not h.kept_logged then
            h.kept_logged = true
            ext.dbg("enemy %s handed to us: kept up (our game wanted it put away)", oid:sub(1, 8))
        end
        return sdk.PreHookResult.SKIP_ORIGINAL
    end
end
local T_SPAWN_BASE = sdk.find_type_definition("app.CharacterSpawnParamBase")
sdk.hook(T_SPAWN_BASE:get_method("requestSuspend()"), guard_suspend, nil)
sdk.hook(T_SPAWN_BASE:get_method("requestSuspend(app.ContextID)"), guard_suspend, nil)

local function sample(snaps, rt)
    local a, b = snaps[#snaps], snaps[#snaps]
    for i = #snaps - 1, 1, -1 do
        if snaps[i].t <= rt then a, b = snaps[i], snaps[i + 1] break end
        a, b = snaps[i], snaps[i]
    end
    local f = 0
    if b.t > a.t then f = math.max(0, math.min(1, (rt - a.t) / (b.t - a.t))) end
    return a, b, f
end

local function peer_render_time(t_now, pid)
    local p = (pid and peers[pid]) or (foes.peer_id and peers[foes.peer_id])
    if p == nil or p.off == nil then return nil end
    return t_now - p.off - cfg.interp_delay
end

foes.kill_step = function(id, e, tries)
    if ext.cutscene_near() then return tries, false end
    if not e.ctx:call("get_IsSpawn") then return tries, false end
    if e.ctx:call("get_IsDead") then return tries, true end
    local ctl = spawn_control(e)
    local go = ctl and ctl:call("getSpawnInstance")
    if ctl and (go == nil or not ctl:call("get_HasCompletedSpawn")) then return tries, false end
    -- no spawn control found for it (spawned by a wave / script, or its area's data not indexed): it
    -- was never killed here and stayed up in this game while dead in the partner's. Its own GameObject.
    if go == nil then
        local okg, g = pcall(e.ctx.call, e.ctx, "get_GameObject")
        go = okg and g or nil
        if go == nil then return tries, false end
    end
    -- (mod31: back to the original) asleep here: woken, it dies on the next try
    if not go:call("get_UpdateSelf") then
        -- (mod39) only near our player (its area loaded): a whole chapter's dead list woke enemies in
        -- areas this game hadn't loaded (the crash the far copies had). Far, it dies when the game wakes it.
        local d = foes.dist_me and foes.dist_me(e)
        if d == nil or d > foes.FAR_IN then return tries, false end
        pcall(go.call, go, "set_UpdateSelf", true)
        return tries, false
    end
    tries = tries + 1
    if foes.puppets[id] then release_puppet(id, true) end
    -- what it drops comes from the owner's game (see "enemy drops")
    if cfg.share_drops then pcall(e.ctx.set_field, e.ctx, "<IsPermitedItemDropnOnDead>k__BackingField", false) end
    local hp = e.ctx:call("get_HitPoint")
    local boss = foes.bosses[e.kind] == true
    if hp and boss then
        if ext.empty_u32 == nil then
            local okm, a = pcall(sdk.create_managed_array, "System.UInt32", 0)
            ext.empty_u32 = okm and a and a:add_ref_permanent() or false
        end
        if ext.empty_u32 then
            pcall(function()
                hp:get_field("<NoDeath>k__BackingField"):call("applyRequestHashSet(System.UInt32[])", ext.empty_u32)
            end)
        end
        pcall(hp.call, hp, "set_Invincible", false)
    end
    local cur = hp and hp:call("get_CurrentHitPoint") or 0
    -- (mod31) a hit held (a cutscene) isn't a try
    if apply_damage(e, 0, math.max(1, cur) + 100, false, not boss or tries > 2) == false then return tries - 1, false end
    if tries >= 6 and not e.ctx:call("get_IsDead") and ctl then ctl_request(ctl, "requestKill") end
    -- (mod31) done only once it's dead here (30 tries at most, was 8): after 8 it counted as done alive,
    -- stayed alive in the host's world (the one saved) and came back later
    return tries, e.ctx:call("get_IsDead") or tries >= 30
end

-- (mod31) the partner's dead, kept per chapter in a file (3 hours): a load screen cleared the list,
-- and an enemy the partner killed where we weren't (not spawned here yet) came back alive
foes.DEAD_FILE = "re9coop_partner_dead.json"
foes.dead_store = function()
    local ch = foes.dead_ch or me.chapter -- (mod39) stored under its own chapter (called on a load too)
    if ch == "" or next(foes.peer_dead or {}) == nil then return end
    do -- (mod41) the signature first: the file is read only when something changed
        local ids0 = {}
        for id in pairs(foes.peer_dead) do ids0[#ids0 + 1] = id end
        table.sort(ids0)
        if ch .. ":" .. table.concat(ids0, ",") == foes.dead_sig then return end
    end
    local okr, sr = pcall(fs.read, foes.DEAD_FILE)
    local okj, d = pcall(json.load_string, okr and sr or "")
    d = (okj and type(d) == "table") and d or {}
    local now_s = os.time()
    for ch, e in pairs(d) do if type(e) ~= "table" or now_s - (e.t or 0) > 3 * 3600 then d[ch] = nil end end
    local ids = {}
    for id in pairs(foes.peer_dead or {}) do ids[#ids + 1] = id end
    table.sort(ids)
    local sig = ch .. ":" .. table.concat(ids, ",")
    if sig == foes.dead_sig then return end
    foes.dead_sig = sig
    d[ch] = { t = now_s, ids = ids }
    pcall(fs.write, foes.DEAD_FILE, json.dump_string(d))
end
foes.dead_clear = function()
    foes.peer_dead, foes.peer_killed, foes.peer_kill_tries, foes.peer_kill_t = {}, {}, {}, {}
    foes.dead_sig = nil
    local ch = foes.dead_ch or me.chapter
    local okr, sr = pcall(fs.read, foes.DEAD_FILE)
    local okj, d = pcall(json.load_string, okr and sr or "")
    if okj and type(d) == "table" and d[ch] then
        d[ch] = nil
        pcall(fs.write, foes.DEAD_FILE, json.dump_string(d))
    end
    ext.dbg("our player died: the partner's saved kills for %s dropped (the retry brings them back)", tostring(ch))
end
foes.dead_load = function()
    local okr, sr = pcall(fs.read, foes.DEAD_FILE)
    local okj, d = pcall(json.load_string, okr and sr or "")
    local e = okj and type(d) == "table" and d[me.chapter]
    if type(e) ~= "table" or os.time() - (e.t or 0) > 3 * 3600 then return 0 end
    local n = 0
    for _, id in ipairs(e.ids or {}) do
        if not foes.peer_dead[id] then foes.peer_dead[id] = true n = n + 1 end
    end
    return n
end

-- Before animation: spawn / put away / puppetize / keep awake / warp the enemies they own.
-- (mod61) one enemy's error doesn't stop the others
foes.each = function(what, id, fn)
    local ok, err = pcall(fn)
    if ok then return end
    local e = foes.index[id]
    ext.fault(string.format("enemy %s (%s)", tostring(e and e.kind), what), err)
end

local function enemies_tick(t_now)
    refresh_index(t_now)
    -- (mod31) the partner's dead of this chapter come back after a load; the list is kept every 5 s
    if foes.dead_loaded ~= me.chapter and me.chapter ~= "" then
        foes.dead_loaded = me.chapter
        foes.dead_ch = me.chapter -- (mod39) the chapter the list belongs to
        local okn, n = pcall(foes.dead_load)
        if okn and n > 0 then ext.dbg("%d enemies the partner killed here come back as dead", n) end
    end
    if t_now >= (foes.dead_store_t or 0) then
        foes.dead_store_t = t_now + 5
        pcall(foes.dead_store)
    end
    pcall(foes.handed_tick, t_now) -- (mod37)
    local cm = character_manager()
    local scene = foes.scene_hold() -- (mod55)
    local rt = peer_render_time(t_now)
    local ok_my, my_pos = pcall(function() return me.go and me.go:call("get_Transform"):call("get_Position") end)
    if not ok_my then my_pos = nil end
    -- (mod58) see foes.story_away
    for id, at in pairs(foes.away) do foes.each("put away", id, function()
        local e = foes.index[id]
        if foes.arbiter then
            -- ours again, without the "kept up" of a hand-over; what the partner still sends of it isn't taken
            if t_now - at < 45 then
                if foes.puppets[id] then release_puppet(id, true) end
                foes.states[id], foes.owner[id] = nil, true
                local h = foes.handed and foes.handed[id]
                if h then
                    if h.ctl_addr ~= 0 and foes.own_ctl then foes.own_ctl[h.ctl_addr] = nil end
                    foes.handed[id] = nil
                end
            end
        elseif e then
            foes.away_n = foes.away_n or {}
            if scene then at = math.max(at, t_now - 10) foes.away[id] = at end -- (mod59) not while a scene holds it
            local st, n = foes.states[id], foes.away_n[id] or 0
            if t_now - at > 20 or (st and st.last > at + 2 and st.flags & F_SPAWNED ~= 0) then
                foes.away[id] = nil -- the host has it up again
            else
                set_owner(id, false)
                if e.ctx:call("get_IsSpawn") and n < 4 and t_now - at > n * 2 and not scene then
                    foes.away_n[id] = n + 1
                    local ctl = spawn_control(e)
                    release_puppet(id, false)
                    if ctl then foes.defer("ctl" .. id, id, e, function() ctl_request(ctl, "requestSuspend") end) end
                    if n == 0 then ext.dbg("enemy %s %s: the host's story put it away, here too", id:sub(1, 8), tostring(e.kind)) end
                end
            end
        end
    end) end
    for id, st in pairs(foes.states) do foes.each("partner's", id, function()
        local e = foes.index[id]
        -- (modified build) a partner's enemy far from our player has no copy here: the partner ahead
        -- made ours spawn and keep updating enemies in areas this game hadn't loaded (both games crashed
        -- in the update, c0000005 on a null array) and we heard their screams and groans from afar.
        -- Hysteresis: a copy is made under FAR_IN m, put away past FAR_OUT m. Bosses keep their copy.
        local s_last = st.snaps and st.snaps[#st.snaps]
        if my_pos and s_last and s_last.pos and not foes.bosses[st.kind or ""] then
            local d = (s_last.pos - my_pos):length()
            if st.far then
                if d < foes.FAR_IN then st.far = false end
            elseif d > foes.FAR_OUT then
                st.far = true
            end
        else
            st.far = false
        end
        local fresh = t_now - st.last < 1.0 and st.chapter == me.chapter and not st.far
        -- the owner's enemy died: ours dies too (its AI back, lethal damage the game's own way), so
        -- this game counts it as dead and plays the death itself. An outright kill: a plain lethal
        -- hit left zombies lying there "alive" (groaning, getting up later). A boss: a plain one first
        -- (its death scene), and it keeps its own no-death on until its last phase, which our copy
        -- never got to (the hit left it standing at 1 HP): cleared in the same frame, again until it is
        -- down. The empty array for that is made once and kept: one made for each call was freed by
        -- Lua while the game still held it (a guest's game crashed 47 s after the first one).
        if e and foes.owner[id] == false and st.flags & F_DEAD ~= 0 and not st.killed and t_now >= (st.kill_t or 0) then
            st.kill_t = t_now + 0.5
            foes.defer("kill" .. id, id, e, function() -- (mod44)
                if foes.states[id] ~= st or st.killed or foes.owner[id] ~= false then return end
                local before = st.kill_tries
                st.kill_tries, st.killed = foes.kill_step(id, e, before or 0)
                -- (mod44) logged when something changed (one line every 0.5 s pushed all the rest out of the log)
                if st.killed or st.kill_tries ~= before then
                    ext.dbg("enemy %s %s dead at partner: kill try %d -> %s", id:sub(1, 8), e.kind or "?", st.kill_tries or 0, st.killed and "dead here" or "not yet")
                end
            end)
        end
        if e and foes.owner[id] == false and not st.killed and not scene and not foes.away[id] then
            local pup = foes.puppets[id]
            local spawned = e.ctx:call("get_IsSpawn")
            if pup and not spawned then -- put to sleep anyway: let go, it gets respawned below
                release_puppet(id, false)
                pup = nil
            end
            if fresh and st.flags & F_SPAWNED ~= 0 then
                -- (mod39) never respawned once dead here: the owner is told instead
                if not spawned and (foes.dead[id] or foes.peer_dead[id]) then
                    if foes.dead[id] and st.owner_id and t_now >= (st.dead_tell_t or 0) then
                        st.dead_tell_t = t_now + 2
                        send_ctrl(string.pack("<Bs1Hs1", MSG.ENEMIES_DEAD, me.chapter, 1, id), st.owner_id)
                    end
                elseif not spawned and t_now >= (st.next_spawn or 0) then
                    -- a never-spawned enemy needs requestSpawn, one that was put away needs requestResume
                    st.next_spawn = t_now + 1.5
                    foes.forced[id] = t_now -- (mod58)
                    st.tries = (st.tries or 0) + 1
                    local ctl = spawn_control(e)
                    if foes.bosses[e.kind or ""] and (st.tries <= 2 or st.tries % 20 == 0) then -- (mod62)
                        ext.dbg("enemy %s %s: the partner has it, asked our game for it (try %d, %s)", id:sub(1, 8), e.kind,
                            st.tries, ctl and "spawn control here" or "no spawn control: its area isn't loaded")
                    end
                    if ctl then
                        local what = st.tries % 2 == 1 and "requestSpawn" or "requestResume"
                        foes.defer("ctl" .. id, id, e, function() if foes.owner[id] == false then ctl_request(ctl, what) end end) -- (mod44, mod55)
                    elseif ext.spawn_by_param then
                        foes.defer("ctl" .. id, id, e, function() ext.spawn_by_param(id, e, st) end)
                    end
                end
            -- (mod37) put away after 2.5 s without the owner's stream (was 1 s): the owner stops sending the
            -- moment it hands the enemy to us, and if the hand-over message came later our copy was put
            -- away first - gone here, handed back
            elseif foes.arbiter and not fresh and spawned and not st.far and st.chapter == me.chapter
                and st.flags & F_DEAD == 0 and t_now - st.last > 2.5
                and (st.owner_id == nil or peers[st.owner_id] == nil or t_now - (peers[st.owner_id].last or 0) > 2.5) then
                -- (mod43) its owner went silent (connection lost): the host runs it, with the health it had,
                -- instead of putting it away - the guest's zombies (a boss!) vanished mid-fight
                foes.assigned[id] = "HOST"
                set_owner(id, true)
                ext.dbg("enemy %s %s: its owner went silent, the host runs it", id:sub(1, 8), tostring(st.kind))
            elseif foes.big(e.kind) and spawned and not st.far and st.chapter == me.chapter and st.flags & F_DEAD == 0 then
                -- (mod55) a boss up here whose owner doesn't send it: never put away (that was the invisible
                -- boss). The host runs it from now on; at a guest it waits, seen, for the host's word.
                if foes.arbiter and t_now - st.last > 2.5 then
                    foes.assigned[id] = "HOST"
                    foes.assigned_t = foes.assigned_t or {}
                    foes.assigned_t[id] = t_now
                    foes.next_full_owners = 0
                    set_owner(id, true)
                    ext.dbg("enemy %s %s: its owner doesn't have it up, the host runs it", id:sub(1, 8), tostring(st.kind))
                end
            elseif not fresh and (pup or spawned) and (st.far or st.chapter ~= me.chapter or t_now - st.last > 2.5)
                and not (st.flags & F_DEAD ~= 0 and ext.cutscene_near()) then
                local ctl = spawn_control(e)
                if ctl then
                    local what = st.flags & F_DEAD ~= 0 and "requestKill" or "requestSuspend"
                    foes.defer("ctl" .. id, id, e, function() if foes.owner[id] == false then ctl_request(ctl, what) end end) -- (mod44, mod55)
                end
                -- (mod39) not put away (no spawn control): kept a hidden copy, not given its AI back - that
                -- made a second zombie here, hunting us, that the partner never saw
                if ctl == nil and pup then pcall(pup.go.call, pup.go, "set_DrawSelf", false) end
                release_puppet(id, false)
            end
        end
        if t_now - st.last > 10 then foes.states[id] = nil end
    end) end
    -- dead enemies reported by partner (including ones already despawned on partner's side)
    for id in pairs(foes.peer_dead) do
        local e = foes.index[id]
        if e and not foes.peer_killed[id] and t_now >= (foes.peer_kill_t[id] or 0) then
            foes.peer_kill_t[id] = t_now + 0.5
            foes.defer("peer_kill" .. id, id, e, function() -- (mod44)
                if not foes.peer_dead[id] or foes.peer_killed[id] then return end
                local tries, done = foes.kill_step(id, e, foes.peer_kill_tries[id] or 0)
                if tries ~= (foes.peer_kill_tries[id] or 0) or done then
                    ext.dbg("enemy %s %s on partner's dead list: kill try %d -> %s", id:sub(1, 8), e.kind or "?", tries, done and "dead here" or "not yet")
                end
                foes.peer_kill_tries[id] = tries
                if done then foes.peer_killed[id] = true end
            end)
        end
    end
    -- what's alive here: ours keep their AI; theirs become puppets (put away if they don't send it)
    for id, e in pairs(foes.index) do foes.each("here", id, function()
        local considered = foes.test == nil or id == foes.test.dst
        if considered and not scene and e.ctx:call("get_IsSpawn") then
            if foes.owner[id] == nil and foes.test == nil then foes.owner[id] = true end
            if foes.owner[id] == true and foes.hidden and foes.hidden[id] and foes.puppets[id] == nil then foes.unhide(id, e) end
            if t_now >= (e.seen_t or 0) then -- (mod55)
                e.seen_t = t_now + 1
                pcall(foes.see_check, id, e, t_now)
            end
            local st = foes.states[id]
            if foes.owner[id] == false and not foes.away[id] and not e.ctx:call("get_IsDead") and not foes.peer_dead[id]
                and not (st and st.flags & F_DEAD ~= 0) and not (st and st.far) then -- (far: put away above)
                local boss = foes.big(e.kind)
                -- (mod41) not with the owner's stream stale (the states loop lets it go: made and let go
                -- again every frame otherwise, for an enemy without a spawn control)
                if foes.puppets[id] == nil and not (st and t_now - st.last > 2.5) then
                    puppetize(id, e, st ~= nil and t_now - st.last < (boss and 2.5 or 1.2) and st.flags & F_SPAWNED ~= 0)
                end
                local orphan_limit = boss and 8.0 or 3.0
                if st == nil or t_now - st.last > orphan_limit then
                    e.orphan_since = e.orphan_since or t_now
                    if boss and foes.arbiter and t_now - e.orphan_since > 3 then -- (mod55) see above
                        e.orphan_since = nil
                        foes.assigned[id] = "HOST"
                        foes.next_full_owners = 0
                        set_owner(id, true)
                        foes.unhide(id, e)
                        ext.dbg("enemy %s %s: up here and nobody sends it, the host runs it", id:sub(1, 8), tostring(e.kind))
                    elseif not boss and t_now - e.orphan_since > orphan_limit then
                        local ctl = spawn_control(e)
                        if ctl then foes.defer("ctl" .. id, id, e, function() if foes.owner[id] == false then ctl_request(ctl, "requestSuspend") end end) end -- (mod44, mod55)
                        local pup_o = foes.puppets[id]
                        if ctl == nil and pup_o then pcall(pup_o.go.call, pup_o.go, "set_DrawSelf", false) end -- (mod39)
                        release_puppet(id, false)
                        e.orphan_since = t_now + 3
                    end
                else
                    e.orphan_since = nil
                end
            end
        end
    end) end
    local count = 0
    for id, pup in pairs(foes.puppets) do foes.each("copy", id, function()
      -- (mod39) its context gone or made again: let go without touching the old object (it may be freed),
      -- and the new one is made a copy again
      if foes.index[id] ~= pup.e then
        release_puppet(id, false)
      elseif scene then -- (mod55) let go whole, AI and all, as in a game alone; a copy again after the scene
        release_puppet(id, true)
      else
        count = count + 1
        local st = foes.states[id]
        local boss = foes.big(pup.kind)
        local has = st ~= nil and #st.snaps > 0 and t_now - st.last < (boss and 2.5 or 1.2)
        local go = pup.go
        -- (modified build) a copy the game put to sleep (its area off here) stays asleep: forced awake and
        -- warped, it updated in an area this game hadn't loaded (both games crashed)
        if not has and not boss then
            -- (mod55) hidden for want of a stream: asleep too. Awake, its body went on hitting and grabbing: the
            -- invisible zombies that put a player down.
            if go:call("get_UpdateSelf") then
                pcall(go.call, go, "set_UpdateSelf", false)
                pup.slept = true
            end
        elseif not go:call("get_UpdateSelf") then
            -- (mod24) near us (our area is loaded there): woken again. Left asleep it stayed invisible
            -- for good while the partner fought it (the copy was never released: their stream goes on).
            if not (st and st.far) then -- (mod28: as the original, kept awake; far ones are put away)
                pcall(go.call, go, "set_UpdateSelf", true)
            else
                has = false
            end
        end
        local show = has or boss -- (mod55) a boss stands still for a gap in the stream, it doesn't vanish
        if go:call("get_DrawSelf") ~= show then go:call("set_DrawSelf", show) end
        if has and cm then
            local rt_p = peer_render_time(t_now, st.owner_id)
            local a, b, f = sample(st.snaps, rt_p or st.snaps[#st.snaps].t)
            local pos = a.pos + (b.pos - a.pos) * f
            if foes.test and foes.test.offset then pos = pos + foes.test.offset end
            pcall(cm.call, cm, WARP_SIG, pup.e.ctx:call("get_ID"), nullable_vec3(pos), nullable_quat(a.rot:slerp(b.rot, f)))
            -- one health for everyone: our copy follows the owner's (it used to keep its full health until
            -- the enemy changed hands, so whatever this game reads off it - weak states, a hit's reaction,
            -- the death once it comes to us - saw a fresh enemy). Down only, never to 0: the owner's death
            -- comes over on its own (F_DEAD) and plays here the game's way.
            if st.hp and st.hp > 0 and t_now >= (pup.hp_t or 0) then
                pup.hp_t = t_now + 0.25
                local want = st.hp
                foes.defer("hp" .. id, id, pup.e, function() -- (mod44)
                    if foes.puppets[id] ~= pup then return end
                    local okh, cur = pcall(function() return pup.e.ctx:call("get_HitPoint"):call("get_CurrentHitPoint") end)
                    if okh and type(cur) == "number" and cur > want then
                        apply_damage(pup.e, 0, cur - want, false, false)
                        foes.stats.hp_synced = (foes.stats.hp_synced or 0) + 1
                    end
                end)
            end
        end
      end
    end) end
    foes.stats.puppets = count
end

local function build_jmap(pup, owner_id)
    local names = foes.names[pup.kind]
    if names == nil then
        local t = now()
        if t - (foes.asked[pup.kind] or 0) > 2 then
            foes.asked[pup.kind] = t
            send_ctrl(string.pack("<Bs1", MSG_REQ_ENEMY_SKEL, pup.kind), owner_id or foes.peer_id)
        end
        return
    end
    local by = {}
    local js = pup.go:call("get_Transform"):call("get_Joints")
    for _, j in ipairs(elements(js) or {}) do by[j:call("get_Name")] = j end
    pup.jmap = {}
    for i, n in ipairs(names) do pup.jmap[i] = by[n] or false end
    pup.j_hip = by["Hip"]
end

-- After animation: the owner's skeleton over the puppet's own (stepped at the owner's send rate).
local function puppets_pose(t_now)
    if foes.scene_hold() then return end -- (mod55)
    for id, pup in pairs(foes.puppets) do foes.each("pose", id, function()
        local st = foes.states[id]
        local grace = foes.big(pup.kind) and 2.5 or 1.2
        if st and #st.snaps > 0 and t_now - st.last < grace then
            local rt = peer_render_time(t_now, st.owner_id)
            local a, b, f = sample(st.snaps, rt or st.snaps[#st.snaps].t)
            local s = (f >= 0.5 and b.j) and b or (a.j and a or b)
            if s.j then
                if pup.jmap == nil then build_jmap(pup, st.owner_id) end
                if pup.jmap then
                    for i, j in ipairs(pup.jmap) do
                        if j and s.j[i] then j:call("set_LocalRotation", s.j[i]) end
                    end
                    if pup.j_hip and s.hip then pup.j_hip:call("set_LocalPosition", s.hip) end
                end
            end
        end
    end) end
end

local function enemies_session(st_net)
    local active, arbiter, peer_id = false, false, nil
    local cpeers, ids = {}, {}
    if cfg.enemy_sync and st_net and st_net.state == "in_lobby" and session.last_members ~= "" then
        for _, m in ipairs(st_net.members or {}) do
            if m.id ~= st_net.me then
                peer_id = peer_id or m.id
                local p = peers[m.id]
                if p and (p.chapter == me.chapter or p.chapter == "") and now() - (p.last or 0) < 6 then
                    cpeers[m.id] = p
                    ids[#ids + 1] = m.id
                end
            end
        end
        active, arbiter = peer_id ~= nil, st_net.is_host
    elseif foes.test and loopback then
        active, arbiter, peer_id = true, false, LOOPBACK_ID
    end
    table.sort(ids)
    local key = table.concat(ids, ",")
    if active ~= foes.active or peer_id ~= foes.peer_id then
        if foes.active then enemies_reset(me.go ~= nil) end
        foes.active, foes.peer_id = active, peer_id
        say("shared enemies: %s", active and (foes.test and "test" or (arbiter and "on (you decide who runs each enemy)" or "on")) or "off")
    elseif key ~= foes.chapter_key then
        foes.next_full_owners = 0 -- (mod39) who runs what, to whoever just came back
        -- Clear stale presence / skeleton caches for peers that left this chapter
        for pid in pairs(foes.presence) do
            if not cpeers[pid] then foes.presence[pid] = nil end
        end
        for pid in pairs(foes.skel_sent) do
            if not cpeers[pid] then foes.skel_sent[pid] = nil end
        end
    end
    foes.chapter_peers, foes.chapter_key = cpeers, key
    foes.arbiter = arbiter
    if foes.test then
        foes.owner[foes.test.src], foes.owner[foes.test.dst] = true, false
    end
end

-- called before animation
local function enemies_update(t_now)
    enemies_session(session.status)
    if foes.active and me.go then enemies_tick(t_now) end
end

foes.sync_dead = function(t_now)
    if me.chapter == "" or foes.test ~= nil then return end
    local need_full_peers = {}
    for pid, p in pairs(foes.chapter_peers) do
        if p.chapter == me.chapter and not foes.dead_sent_peers[pid] then
            need_full_peers[#need_full_peers + 1] = pid
        end
    end
    if #need_full_peers == 0 and t_now < (foes.next_dead_scan or 0) then return end
    foes.next_dead_scan = t_now + 0.5
    refresh_index(t_now)
    if next(foes.index) == nil then return end
    local newly = {}
    for id, e in pairs(foes.index) do
        if e.ctx:call("get_IsDead") and not foes.dead[id] then
            foes.dead[id] = true
            newly[#newly + 1] = id
        end
    end
    if #newly > 0 then
        for i = 1, #newly, 50 do
            local j = math.min(#newly, i + 49)
            local t = { string.pack("<Bs1H", MSG.ENEMIES_DEAD, me.chapter, j - i + 1) }
            for k = i, j do t[#t + 1] = string.pack("<s1", newly[k]) end
            local blob = table.concat(t)
            for pid in pairs(foes.chapter_peers) do
                if foes.dead_sent_peers[pid] then send_ctrl(blob, pid) end
            end
        end
    end
    if #need_full_peers > 0 then
        local all_dead = {}
        for id in pairs(foes.dead) do all_dead[#all_dead + 1] = id end
        for _, pid in ipairs(need_full_peers) do
            foes.dead_sent_peers[pid] = true
            for i = 1, #all_dead, 50 do
                local j = math.min(#all_dead, i + 49)
                local t = { string.pack("<Bs1H", MSG.ENEMIES_DEAD, me.chapter, j - i + 1) }
                for k = i, j do t[#t + 1] = string.pack("<s1", all_dead[k]) end
                send_ctrl(table.concat(t), pid)
            end
        end
    end
end

-- called after animation
local function enemies_late(t_now)
    if not foes.active or me.go == nil then return end
    local together = foes.test ~= nil or next(foes.chapter_peers) ~= nil
    if foes.arbiter and not foes.test then arbitrate(t_now) end
    if together then
        send_owned(t_now)
        foes.sync_dead(t_now)
        if not foes.arbiter and not foes.test then send_presence(t_now) end
    end
    puppets_pose(t_now)
    if #foes.dmg_out > 0 then
        local out = foes.dmg_out
        foes.dmg_out = {}
        for _, item in ipairs(out) do send_ctrl(item.blob, item.to) end
        foes.stats.dmg_sent = foes.stats.dmg_sent + #out
    end
end


-------------------------------------------------------------------------------------------------
-- shared doors and pickups
-------------------------------------------------------------------------------------------------
-- Doors (app.GmDoorV3): what is shared is the door's angle (_CurrAngle), not what moved it. A door
-- moves with the player's own body: walked into, it's pushed by contact every frame (hundreds of
-- GmDoorV3.addForce calls); opened with the interact key, it follows the player's hand
-- (IGimmickDoor.requestInteractOpen puts it under external control, the player's motion turns it).
-- Replaying a push on the partner's copy hardly moved it (0.2 degrees) and an interact open not at all,
-- so the partner walked through a closed door. Now the game whose player moves a door sends its angle
-- 15 times a second while it moves and once more when it stops; the partner's game turns its copy to
-- that angle (written into _CurrAngle and _TargetAngle every frame, at most 360 degrees a second: the
-- door's own update turns its hinge joint from them) and holds it while the stream goes on, and a
-- door left open there stays open here (its own auto-close would shut it through the partner). A door our
-- own player is pushing just now is ours: the partner's angle waits. Pickups: when an item (app.ItemCore) is picked up here, the partner's copy of it is
-- despawned through its ItemContext (set_IsSpawn(false)), the way the game removes taken items.
-- Doors and items are matched by their scene GUIDs (GimmickCore / ItemCore context IDs). Items made
-- at runtime (enemy drops) have per-PC IDs and aren't shared. Key-locked doors aren't unlocked for
-- the partner yet.
local world, world_shared, world_late
do
local DOOR_AUTO_CLOSE = 1
-- GmDoorV3.ActionType: only pushes are shared (Normal 0, UniformSpeed 2); Lock 3 is a locked door's
-- rattle (a door still locked in the partner's game made ours rattle shut and not let us through),
-- Const / MotionSync belong to the pusher's own animation
local DOOR_SHARED = { [0] = true, [2] = true }
local T_DOOR_REQUEST = "app.GmDoorV3.RequestInfo"
local M_DOOR_FORCE = sdk.find_type_definition("app.GmDoorV3"):get_method("addForce(app.GmDoorV3.RequestInfo)")
local M_ITEM_PICKED = sdk.find_type_definition("app.ItemCore"):get_method("notifyPickupped(System.Boolean)")
local TYPE_DOOR = sdk.typeof("app.GmDoorV3")
local TYPE_ITEM = sdk.typeof("app.ItemCore")
local TYPE_GIMMICK_CORE = sdk.typeof("app.GimmickCore")
local T_SCENE_MANAGER = sdk.find_type_definition("via.SceneManager")

world = {
    doors = {}, door_ids = {},  -- id -> GmDoorV3, GmDoorV3 address -> id
    items = {}, item_ids = {},  -- id -> ItemCore, ItemCore address -> id
    index_t = 0, index_chapter = "",
    applying = false,           -- true while we push a door / remove an item for the partner
    applied_at = {},            -- door id -> when we last pushed it for the partner (echo guard)
    sent_at = {},               -- door id -> when we last sent a push (rate limit)
    out = {},
    taken = {},                 -- item id -> true: what we picked up in this scene (shared kinds)
    pending_taken = {},         -- item id -> chapter: taken msgs received before item/scene was ready
    stats = { doors_sent = 0, doors_applied = 0, items_sent = 0, items_applied = 0 },
}

world_reset = function()
    world.doors, world.door_ids, world.items, world.item_ids, world.taken = {}, {}, {}, {}, {}
    world.pending_taken = {}
    world.pos_ids = {}
    world.index_t, world.applied_at, world.sent_at, world.out = 0, {}, {}, {}
    -- door angle state from the scene we left: a drive or a "mine" mark kept across a load screen
    -- moved (or froze) the same door in the next visit; init_key cleared so the host sends again
    world.mine_at = {}
    if world.angle then
        local A = world.angle
        A.last, A.moving, A.sent_at, A.drive, A.pending, A.driven_at = {}, {}, {}, {}, {}, {}
        A.init_key, A.next = nil, 0
    end
end

-- the host's game is the one door angles agree on: its initial sync and, when both players move a
-- door at once, its angle win (each side kept its own and the doors stayed different, or flapped)
world.door_host = function()
    if loopback then return true end
    local st = session.status
    return st ~= nil and st.is_host == true
end
world.door_from_host = function(from)
    local st = session.status
    return st ~= nil and st.owner ~= nil and st.owner ~= "" and from == st.owner
end

local function scene_components(type_obj)
    local sm = sdk.get_native_singleton("via.SceneManager")
    local scene = sm and sdk.call_native_func(sm, T_SCENE_MANAGER, "get_CurrentScene")
    local arr = scene and scene:call("findComponents(System.Type)", type_obj)
    -- now and then the call hands back something that isn't an array
    local ok, list = pcall(function() return arr and arr:get_elements() end)
    return ok and list or {}
end

-- (mod46) an all-zero id is no id: every door made without one had the same, and one door's angle went
-- to another (or waited for good, "door 00000000 ... no such door loaded here")
local function no_id(id)
    return type(id) ~= "string" or id:find("[^0%-{}]") == nil
end

local function id_string(holder)
    local ok, id = pcall(function() return holder:call("get_ContextID"):call("ToString") end)
    return ok and not no_id(id) and id or nil
end

local function refresh_world(t_now, force)
    if not force and t_now < world.index_t and world.index_chapter == me.chapter then return end
    local doors, door_ids, items, item_ids = {}, {}, {}, {}
    local by_pos, pos_ids = {}, {} -- (only doors still here: an address may be used again)
    for _, d in ipairs(scene_components(TYPE_DOOR)) do
        local ok_id, id = pcall(function()
            local core = d:call("get_GameObject"):call("getComponent(System.Type)", TYPE_GIMMICK_CORE)
            return core and id_string(core) or nil
        end)
        if ok_id and id then
            doors[id], door_ids[d:get_address()] = d, id
        else
            -- (mod48) no id of its own: named by where it stands, the same in both games. Two at one spot
            -- can't be told apart: neither is shared.
            local a = d:get_address()
            local okp, pid = pcall(function()
                if world.pos_ids and world.pos_ids[a] then return world.pos_ids[a] end
                local p = d:call("get_GameObject"):call("get_Transform"):call("get_Position")
                return string.format("pos:%.1f,%.1f,%.1f", p.x, p.y, p.z)
            end)
            if okp and pid then
                pos_ids[a] = pid
                if by_pos[pid] == nil then by_pos[pid] = d else by_pos[pid] = false end
            end
        end
    end
    for pid, d in pairs(by_pos) do
        if d then doors[pid], door_ids[d:get_address()] = d, pid end
    end
    for _, it in ipairs(scene_components(TYPE_ITEM)) do
        local id = id_string(it)
        if id then items[id], item_ids[it:get_address()] = it, id end
    end
    world.doors, world.door_ids, world.items, world.item_ids = doors, door_ids, items, item_ids
    world.pos_ids = pos_ids
    local warming = t_now - (me.loaded_at or 0) < 12 or (world.angle and world.angle.pending and next(world.angle.pending) ~= nil)
    world.index_t = t_now + ((next(doors) ~= nil and not warming) and 5 or 0.5)
    world.index_chapter = me.chapter
end

world.scene_components = scene_components
world.refresh = function(t) return refresh_world(t) end

-- An enemy the owner has up that has no spawn control here yet (a boss before its entrance: C100
-- comes in at its arena through one of its spawn params): through the spawn param of its kind that
-- manages it, the one nearest to where the owner has it.
ext.spawn_by_param = function(id, e, st)
    local kind = e.kind or ""
    local td = kind:sub(1, 3) == "cp_" and sdk.find_type_definition("app.Cp_" .. kind:sub(4) .. "SpawnParam")
    if not td then return end
    local s = st.snaps and st.snaps[#st.snaps]
    -- the params of a kind, looked up once per 3 s (several of its enemies may be waiting)
    ext.param_cache = ext.param_cache or {}
    local c = ext.param_cache[kind]
    local t = now()
    if c == nil or t > c.t or c.chapter ~= me.chapter then -- never objects of a chapter left behind
        c = { t = t + 3, chapter = me.chapter, list = scene_components(td:get_runtime_type()) }
        ext.param_cache[kind] = c
    end
    local best, best_d
    for _, prm in ipairs(c.list) do
        local ok, mid = pcall(function() return prm:call("get_ManagedContextID"):call("ToString") end)
        if ok and mid == id then
            local d = 0
            if s and s.pos then
                local okp, pp = pcall(function() return prm:call("get_GameObject"):call("get_Transform"):call("get_Position") end)
                d = okp and (pp - s.pos):length() or 1e9
            end
            if best == nil or d < best_d then best, best_d = prm, d end
        end
    end
    if best then
        pcall(best.call, best, "permitSpawn(System.Boolean)", true)
        if pcall(best.call, best, "requestSpawn") then foes.stats.param_spawns = (foes.stats.param_spawns or 0) + 1 end
    end
end

world_shared = function()
    if me.go == nil or not cfg.world_sync then return false end
    if _G.re9coop_test_shared then return true end -- dev bridge only
    if loopback then return true end
    if ext.fresh_hold and ext.fresh_hold() then return false end -- a guest on their own save
    local st_net = session.status
    return st_net ~= nil and st_net.state == "in_lobby" and session.last_members ~= ""
end

-- our own player moving a door: it's ours for a moment (the partner's angle for it waits). Walked
-- into: pushes of ActionType Normal; opened with the interact key: requestInteractOpen with our
-- player next to it. Not UniformSpeed pushes: a closing door pushes itself with those every frame
-- (force 3000, direction -1), and counted as ours they threw away every angle the partner sent.
sdk.hook(M_DOOR_FORCE, function(args)
    if world.applying or not world_shared() then return end
    local id = world.door_ids[sdk.to_int64(args[2])]
    if id == nil then return end
    local info = sdk.to_managed_object(args[3])
    if info == nil or (info:get_field("ActionType") or 0) ~= 0 then return end
    -- the partner's angles are turning this door into our player just now: that contact is the door
    -- hitting us, not us pushing it. Counted as ours it dropped the partner's drive and both games sent
    -- their own angles (the door swung back and forth, or opened by itself for one of them)
    local dv = world.angle and world.angle.drive[id]
    if dv and (not dv.final or now() - dv.t < 0.5) then return end
    world.mine_at = world.mine_at or {}
    world.mine_at[id] = now()
end, nil)
for _, m in ipairs(sdk.find_type_definition("app.GmDoorV3"):get_methods()) do
    if m:get_name():find("requestInteractOpen", 1, true) then
        sdk.hook(m, function(args)
            if world.applying or me.go == nil then return end
            local id = world.door_ids[sdk.to_int64(args[2])]
            local d = id and world.doors[id]
            if d == nil then return end
            local ok_dp, dp = pcall(function() return d:call("get_GameObject"):call("get_Transform"):call("get_Position") end)
            local ok_mp, mp = pcall(function() return me.go and me.go:call("get_Transform"):call("get_Position") end)
            if ok_dp and ok_mp and dp and mp and (dp - mp):length() < 2.5 then
                world.mine_at = world.mine_at or {}
                world.mine_at[id] = now() + 1.5 -- the hand's turn takes a while
            end
        end, nil)
    end
end

-- the angles of the doors moving here, and the partner's we turn our copies to
world.angle = { last = {}, moving = {}, sent_at = {}, drive = {}, pending = {}, next = 0, late_t = nil }
-- 30 Hz / 720 deg/s: at 15 Hz and 360 deg/s a kicked or sprinted-through door trailed the partner by
-- a few hundred ms and moved in steps
local DOOR_SEND_HZ, DOOR_DEG_PER_S = 30, 720
world.angle_scan = function(t_now)
    local A = world.angle
    if t_now < A.next then return end
    A.next = t_now + 1 / DOOR_SEND_HZ
    local ready_peers = {}
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and p.chapter == me.chapter and #p.snaps > 0 then ready_peers[#ready_peers + 1] = pid end
    end
    table.sort(ready_peers)
    local pkey = (#ready_peers > 0 and next(world.doors) ~= nil) and (me.chapter .. "|" .. table.concat(ready_peers, ",")) or nil
    local sync_init = pkey ~= nil and pkey ~= A.init_key
    if sync_init then A.init_key = pkey end
    -- only the host's doors are sent at a (re)join: a guest just out of a load screen has the doors as
    -- its load left them (open in its save, say) and sending those opened the host's doors by themselves
    if sync_init and not world.door_host() then sync_init = false end
    for id, d in pairs(world.doors) do
        local okb, blk = pcall(function()
            if d:call("get_IsActionTypeLock") == true or d:get_field("_IsOperateBlock") == true then return true end
            local dd = d:get_field("_GmDoorData")
            return dd and dd:get_field("_IsConstMode") == true
        end)
        local ok, a = false, nil
        if not (okb and blk) then ok, a = pcall(d.get_field, d, "_CurrAngle") end
        if ok and type(a) == "number" then
            local la = A.last[id]
            A.last[id] = a
            if sync_init and math.abs(a) > 5.0 and #world.out < 48 then
                world.out[#world.out + 1] = string.pack("<Bs1s1fB", MSG.DOOR_ANGLE, me.chapter, id, a, 1)
            elseif A.drive[id] == nil and t_now - (A.driven_at and A.driven_at[id] or -10) > 0.5 and #world.out < 48 then
                if la and math.abs(a - la) > 0.3 then
                    A.moving[id] = t_now
                    world.out[#world.out + 1] = string.pack("<Bs1s1fB", MSG.DOOR_ANGLE, me.chapter, id, a, 0)
                elseif A.moving[id] and t_now - A.moving[id] > 0.3 then
                    A.moving[id] = nil
                    world.out[#world.out + 1] = string.pack("<Bs1s1fB", MSG.DOOR_ANGLE, me.chapter, id, a, 1)
                end
            end
        end
    end
end

world.angle_ctrl = function(data, from)
    local _, chapter, id, a, final = string.unpack("<Bs1s1fB", data)
    if no_id(id) then return end -- (mod46)
    if chapter ~= me.chapter then ext.dbg("door %s angle %.1f dropped: partner in %s", id:sub(1, 8), a, chapter) return end
    if now() - ((world.mine_at or {})[id] or -10) < 1.5 then -- ours just now
        -- both moving it: the host's angle wins (a guest lets go of it), the host keeps its own
        if not world.door_from_host(from) or world.door_host() then
            ext.dbg("door %s angle %.1f dropped: ours (we moved it %.2f s ago)", id:sub(1, 8), a, now() - world.mine_at[id])
            return
        end
        world.mine_at[id] = nil
    end
    if final == 1 then ext.dbg("door %s final angle %.1f from partner", id:sub(1, 8), a) end
    if world.doors[id] == nil and now() - (world.forced_t or -10) > 1 then
        world.forced_t = now()
        refresh_world(now(), true)
    end
    if world.doors[id] == nil then
        ext.dbg("door %s angle %.1f waits: no such door loaded here", id:sub(1, 8), a)
        world.angle.pending[id] = { chapter = chapter, target = a, t = now(), final = final == 1 }
        return
    end
    world.angle.pending[id] = nil
    world.angle.drive[id] = { target = a, t = now(), final = final == 1 }
    world.stats.doors_applied = world.stats.doors_applied + 1
end

-- every frame: our copies of the doors the partner moves, turned toward the partner's angle
re.on_application_entry("LateUpdateBehavior", function()
    local A = world.angle
    local t = now()
    local dt = math.min(0.1, t - (A.late_t or t))
    A.late_t = t
    if next(A.drive) == nil then return end
    A.driven_at = A.driven_at or {}
    for id, dv in pairs(A.drive) do
        local d = world.doors[id]
        local ok, cur = pcall(function() return d and d:get_field("_CurrAngle") end)
        -- (mod23) a door never touched here (_IsFirstTouch: its first opening plays its own animation)
        -- follows the partner who opened it: the first touch is cleared. It ended the drive: the door
        -- stood open in the partner's game and shut here.
        pcall(function()
            if d and d:get_field("_IsFirstTouch") == true and d:call("get_IsActionTypeLock") ~= true
                and d:get_field("_IsOperateBlock") ~= true and d:get_field("_IsExternalControl") ~= true then
                d:set_field("_IsFirstTouch", false)
            end
        end)
        local ok_busy, busy = pcall(function()
            return d and (d:call("get_IsActionTypeLock") == true or d:get_field("_IsOperateBlock") == true
                or d:get_field("_IsExternalControl") == true or d:get_field("_IsFirstTouch") == true)
        end)
        local quiet = t - dv.t
        local auto_hold = dv.final and math.abs(dv.target) > 10 and (pcall(function() return d:get_field("_IsAutoCloseEnable") == true end) and d:get_field("_IsAutoCloseEnable") == true)
        local max_hold = auto_hold and 8.0 or (dv.final and 2.5 or 3.0)
        -- a door a shared NPC (a puppet here) went through: the host's copy stays open there, ours swung
        -- shut by itself once the host's angle stopped coming (Gm08_022/023 closed behind the guest's
        -- nurse). Held at the host's angle until the host's moves again (a new drive) or we touch it.
        if ext.npc and dv.final and math.abs(dv.target) > 10 then
            if not dv.npc and ext.npc.near_door(d) then dv.npc = true end
            if dv.npc then max_hold = 600.0 end
        end
        if not ok or type(cur) ~= "number" or (ok_busy and busy) or quiet > max_hold or t - ((world.mine_at or {})[id] or -10) < 1.5 then
            ext.dbg("door %s drive ended at %.1f (target %.1f): %s", id:sub(1, 8), type(cur) == "number" and cur or -1, dv.target,
                not ok and "door gone" or (ok_busy and busy) and "door busy (locked / interact / first touch / operate block)"
                or quiet > max_hold and string.format("no word for %.1f s", quiet) or "we moved it")
            -- locked behind the NPC (the host's game shuts Gm08_023 and locks it once the nurse is
            -- through; a locked door's angle isn't sent, so ours stayed open): shut it here too
            if dv.npc and ok_busy and busy and pcall(function() return d:call("get_IsActionTypeLock") == true end)
                and d:call("get_IsActionTypeLock") == true then
                pcall(d.set_field, d, "_CurrAngle", 0.0)
                pcall(d.set_field, d, "_TargetAngle", 0.0)
                A.last[id] = 0.0
            end
            A.drive[id] = nil
        else
            local step = DOOR_DEG_PER_S * math.max(dt, 1 / 120)
            local new = cur + math.max(-step, math.min(step, dv.target - cur))
            pcall(d.set_field, d, "_CurrAngle", new)
            pcall(d.set_field, d, "_TargetAngle", new)
            A.driven_at[id] = t
            A.last[id] = new
            if dv.final and math.abs(dv.target) < 2.0 and math.abs(new - dv.target) < 1.0 and quiet > 0.35 then A.drive[id] = nil end
        end
    end
end)

-- Items each player gets their own copy of: picking one up here leaves the partner's copy for them
-- (weapons, key items, files, maps, upgrades...). Ammo, healing and crafting materials are shared:
-- whoever takes them first (unless "each player picks up their own" is on).
local PERSONAL = { Weapon = true, SubWeapon = true, Armor = true, Attachment = true, Charm = true, KeyItem = true,
    Map = true, Procedure = true, Storage = true, Flag = true, Other = true }
local item_cats = {}

local function item_category(core)
    local ok, id = pcall(core.call, core, "get_ItemID")
    local name = ok and id and id:get_field("_Name")
    if not name then return nil end
    local cat = item_cats[name]
    if cat == nil then
        local m = sdk.get_managed_singleton("app.ItemManager")
        local catalog = m and m:get_field("_ItemCatalog")
        local okd, d = pcall(function() return catalog:call("getValue(app.ItemID, app.ItemDetailData)", id, nil) end)
        local okc, c = pcall(function() return d:get_field("_ItemCategory"):call("ToString") end)
        cat = (okd and okc and c) or false
        item_cats[name] = cat
    end
    return cat or nil
end
world.item_category = item_category
world.PERSONAL = PERSONAL

sdk.hook(M_ITEM_PICKED, function(args)
    world.picked_t = now() -- (a key item picked up is no story's second copy: see fresh.dedupe_keys)
    if world.applying or not world_shared() or (sdk.to_int64(args[3]) & 1) == 0 then return end
    if cfg.pickups_for_both then return end
    local core = sdk.to_managed_object(args[2])
    if core and PERSONAL[item_category(core) or ""] then return end
    local id = world.item_ids[sdk.to_int64(args[2])]
    if id and #world.out < 32 then
        world.out[#world.out + 1] = string.pack("<Bs1s1", MSG_ITEM_TAKEN, me.chapter, id)
        world.taken[id] = true
    end
end, nil)

world_ctrl = function(from, kind, data)
    if not world_shared() then return end
    refresh_world(now())
    if kind == MSG.DOOR_ANGLE then
        world.angle_ctrl(data, from)
    elseif kind == MSG.GIM_JOINT then
        if ext.joint_ctrl then ext.joint_ctrl(data) end
    elseif kind == MSG_DOOR then
        local _, chapter, id, action, force, dir = string.unpack("<Bs1s1BfI4", data)
        local door = chapter == me.chapter and world.doors[id]
        if not door or not DOOR_SHARED[action] then return end
        -- a door we're pushing ourselves just now: ours (two pushes fighting held it half open)
        if now() - ((world.mine_at or {})[id] or -10) < 1.5 then return end
        local info = sdk.create_instance(T_DOOR_REQUEST)
        if info then info = info:add_ref() end -- (modified build) the door may keep the request
        if info == nil then return end
        info:set_field("ActionType", action)
        info:set_field("Force", force)
        info:set_field("ForceDir", int32(dir))
        world.applying = true
        pcall(door.call, door, "addForce(app.GmDoorV3.RequestInfo)", info)
        world.applying = false
        world.applied_at[id] = now()
        world.stats.doors_applied = world.stats.doors_applied + 1
    elseif kind == MSG_ITEM_TAKEN then
        local _, chapter, id = string.unpack("<Bs1s1", data)
        local item = chapter == me.chapter and world.items[id]
        if not item then
            world.pending_taken[id] = chapter
            return
        end
        world.pending_taken[id] = nil
        local ctx = item:get_field("_Context")
        if ctx and ctx:call("get_IsSpawn") then
            world.applying = true
            pcall(ctx.call, ctx, "set_IsSpawn", false)
            world.applying = false
            world.stats.items_applied = world.stats.items_applied + 1
        end
    end
end

world_late = function(t_now)
    if ext.npc_doors_late then ext.npc_doors_late(t_now) end
    if not world_shared() then return end
    refresh_world(t_now)
    if next(world.angle.pending) ~= nil then
        for id, pv in pairs(world.angle.pending) do
            if pv.chapter ~= me.chapter or t_now - pv.t > 15 then
                world.angle.pending[id] = nil
            elseif world.doors[id] ~= nil then
                world.angle.pending[id] = nil
                if t_now - ((world.mine_at or {})[id] or -10) >= 1.5 then
                    world.angle.drive[id] = { target = pv.target, t = t_now, final = pv.final }
                    world.stats.doors_applied = world.stats.doors_applied + 1
                end
            end
        end
    end
    if next(world.pending_taken) ~= nil then
        for id, chapter in pairs(world.pending_taken) do
            if chapter ~= me.chapter then
                world.pending_taken[id] = nil
            else
                local item = world.items[id]
                if item then
                    world.pending_taken[id] = nil
                    local ctx = item:get_field("_Context")
                    if ctx and ctx:call("get_IsSpawn") then
                        world.applying = true
                        pcall(ctx.call, ctx, "set_IsSpawn", false)
                        world.applying = false
                        world.stats.items_applied = world.stats.items_applied + 1
                    end
                end
            end
        end
    end
    world.angle_scan(t_now)
    if ext.joint_scan then pcall(ext.joint_scan, t_now) end
    if ext.elev then ext.try("elevator error", ext.elev.tick, t_now) end -- (mod68)
    if #world.out == 0 then return end
    local out = world.out
    world.out = {}
    for _, blob in ipairs(out) do
        local kind = string.byte(blob, 1)
        send_ctrl(blob)
        if kind == MSG_DOOR or kind == MSG.DOOR_ANGLE then
            world.stats.doors_sent = world.stats.doors_sent + 1
        else
            world.stats.items_sent = world.stats.items_sent + 1
        end
    end
end
end

-- Let NPC companions (e.g. cp_E600 in Chap3_10) push open unlocked doors along their nav path when
-- the game's RoleAction doesn't push a regular GmDoorV3 leaf for them.
;(function()
local T_RAD = sdk.typeof("app.CharacterRoleActionDriver")
local T_NPC_ACT = sdk.typeof("app.NPCActionDriver")
local T_NAV_SUP = sdk.typeof("app.NavigationSupporter")
local T_DBL = sdk.typeof("app.GmDoubleDoorV3")
local T_REQ = "app.GmDoorV3.RequestInfo"
local M_FORCE = sdk.find_type_definition("app.GmDoorV3"):get_method("addForce(app.GmDoorV3.RequestInfo)")
local npc_cache = { t = 0, chap = "", list = {}, req = nil, dbl = {} }
ext.npc_cache = npc_cache

local function double_door_locked(dgo)
    local cur = dgo
    for _ = 1, 3 do
        if cur == nil then break end
        local dbl = cur:call("getComponent(System.Type)", T_DBL)
        if dbl then return dbl:get_field("_IsDoubleDoorLock") == true end
        local okp, par = pcall(function() return cur:call("get_Transform"):call("get_Parent") end)
        cur = okp and par and par:call("get_GameObject") or nil
    end
    return false
end

local function refresh_npcs(t_now)
    if t_now < npc_cache.t and npc_cache.chap == me.chapter then return npc_cache.list end
    npc_cache.t, npc_cache.chap = t_now + 2.0, me.chapter
    local out = {}
    for _, rad in ipairs(world.scene_components(T_RAD)) do
        local ok, go = pcall(rad.call, rad, "get_GameObject")
        local nad = ok and go and go:call("getComponent(System.Type)", T_NPC_ACT)
        local ns = nad and go:call("getComponent(System.Type)", T_NAV_SUP)
        if ns then out[#out + 1] = { go = go, ns = ns } end
    end
    npc_cache.list = out
    return out
end

ext.npc_doors_late = function(t_now)
    if me.go == nil or in_cutscene() then return end
    local cm = character_manager()
    local npcs = cm and cm:get_field("<NPCContextList>k__BackingField")
    local okc, cnt = pcall(function() return npcs and npcs:call("get_Count") end)
    if not okc or not cnt or cnt == 0 then return end
    local list = refresh_npcs(t_now)
    if #list == 0 then return end
    world.refresh(t_now)
    if next(world.doors) == nil then return end
    for _, npc in ipairs(list) do
        local ok_st, st = pcall(npc.ns.call, npc.ns, "get_State")
        local ok_dv, dv = pcall(npc.ns.get_field, npc.ns, "<DirectionVector>k__BackingField")
        -- a shared NPC run by the host (a puppet here) pushes nothing: the host's copy opens the doors
        -- and their angles come from the host (a guest's push too fought them: the leaves of Gm08_023
        -- ended up swung the other way)
        local puppet = ext.npc and ext.npc.is_puppet(npc.go)
        local ok_np, np = pcall(function() return npc.go:call("get_Transform"):call("get_Position") end)
        if not puppet and ok_st and st == 1 and ok_dv and dv and (dv.x * dv.x + dv.z * dv.z) > 0.04 and ok_np and np then
            for id, d in pairs(world.doors) do
                if not (world.angle and world.angle.drive and world.angle.drive[id]) then
                    local ok_dgo, dgo = pcall(d.call, d, "get_GameObject")
                    local ok_dp, dp = pcall(function() return dgo and dgo:call("get_Transform"):call("get_Position") end)
                    if ok_dgo and ok_dp and dp and math.abs(dp.y - np.y) < 1.3 then
                        local dx, dz = dp.x - np.x, dp.z - np.z
                        local dsq = dx * dx + dz * dz
                        if dsq < 2.1 and (dx * dv.x + dz * dv.z) > -0.15 then
                            local ok_can, can = pcall(function()
                                if d:call("get_IsActionTypeLock") == true or d:call("app.IGimmickDoor.get_IsLockDoor") == true then return false end
                                if d:get_field("_IsOperateBlock") == true or d:get_field("_IsExternalControl") == true then return false end
                                local dd = d:get_field("_GmDoorData")
                                if dd and (dd:get_field("_IsConstMode") == true or dd:get_field("_IsMotionFollowMode") == true) then return false end
                                local ang = d:get_field("_CurrAngle")
                                if type(ang) ~= "number" or math.abs(ang) >= 65 then return false end
                                return not double_door_locked(dgo)
                            end)
                            if ok_can and can then
                                local ok_q, q = pcall(function() return dgo:call("get_Transform"):call("get_Rotation") end)
                                if ok_q and q then
                                    local fz = q * Vector3f.new(0, 0, 1)
                                    local tx, tz = -fz.z, fz.x
                                    local sign = (tx * dv.x + tz * dv.z) >= 0 and 1 or -1
                                    if npc_cache.req == nil then npc_cache.req = sdk.create_instance(T_REQ):add_ref() end
                                    if npc_cache.req then
                                        npc_cache.req:set_field("ActionType", 0)
                                        npc_cache.req:set_field("Force", 4500.0)
                                        npc_cache.req:set_field("ForceDir", int32(sign))
                                        pcall(M_FORCE.call, M_FORCE, d, npc_cache.req)
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end
end)()

-------------------------------------------------------------------------------------------------
-- shared NPC companions: the host's game runs them, the others show the host's
-------------------------------------------------------------------------------------------------
-- NPCs (CharacterManager.<NPCContextList>, e.g. the nurse cp_E600 in Chap3_10) have the same scene
-- GUID in every game, like enemies. Each game used to run its own copy: the host's nurse waited by the
-- elevator while the guest's led the guest to the doors. Ownership (PROTO 22): like an enemy, an NPC is
-- run by the player nearest to it (the lobby owner decides twice a second, 3 m of hysteresis, never a
-- downed player, not during a cutscene; MSG.NPC_OWNERS). It leads, waits for and reacts to that player,
-- so a guest who walks ahead takes the NPC along (it used to wait for the host's player only: FF_01, the
-- mother came back down the stairs each time the host did). The owner sends it 15 times
-- a second on the enemy channel (MSG.NPC: place, facing, its NavigationSupporter state and direction,
-- and its skeleton with a hash of the joint names). A guest's copy with a fresh state from the host
-- becomes a puppet: its AI (think, lock-on, turn, out of area, NPCActionDriver, RoleAction) is off, it
-- is warped to the host's place before animation and posed from the host's skeleton after it. Doors:
-- the host's copy pushes them (ext.npc_doors_late) and their angles come over like any door's; a
-- puppet pushes none (the two pushes fought). In a cutscene (here or the host's) or with no word from the host for 2 s (the host's
-- copy put away, the host elsewhere), the guest's copy gets its own AI back.
;(function()
local NPC_HEAD = "<Bs1s1dBfffhhhhBhh"
local NF_POSE, NF_CUT = 1, 2
local T_NS = sdk.typeof("app.NavigationSupporter")
local T_OFF = { sdk.typeof("app.NPCActionDriver"), sdk.typeof("app.CharacterRoleActionDriver"),
    sdk.typeof("app.NPCLockOnTargetDriver") }
local npc = { index = {}, index_t = 0, index_chapter = "", states = {}, puppets = {}, nav = {}, next_send = 0,
    owner = {}, owner_chapter = "", next_arbitrate = 0, -- id -> owner's peer id (arbiter: "HOST" for ours)
    mine = {},            -- id -> true: we run it (unassigned NPCs are the lobby owner's)
    stats = { sent = 0, recv = 0, puppets = 0, warps = 0, posed = 0 } }
ext.npc = npc

local function names_hash(names)
    local h = 5381
    for _, n in ipairs(names) do
        for i = 1, #n do h = (h * 33 + n:byte(i)) & 0xFFFFFFFF end
        h = (h * 33 + 44) & 0xFFFFFFFF
    end
    return h
end

local function joints_of(go, kind)
    local jt = enemy_joints(go, kind)
    if jt and jt.hash == nil then jt.hash = names_hash(jt.names) end
    return jt
end

local function sharing()
    return cfg.npc_sync ~= false and foes.active and foes.test == nil and next(foes.chapter_peers) ~= nil
end

local function refresh(t_now)
    if t_now < npc.index_t and npc.index_chapter == me.chapter then return end
    npc.index_t, npc.index_chapter = t_now + 2, me.chapter
    local cm = character_manager()
    local list = cm and cm:get_field("<NPCContextList>k__BackingField")
    local okc, cnt = pcall(function() return list and list:call("get_Count") end)
    local idx = {}
    if okc and cnt then
        for i = 0, cnt - 1 do
            local ok, ctx = pcall(list.call, list, "get_Item", i)
            local okid, id = pcall(function() return ctx:call("get_ID"):call("ToString") end)
            if ok and ctx and okid and id then
                local e = npc.index[id]
                if e == nil or e.ctx:get_address() ~= ctx:get_address() then
                    local okk, kind = pcall(function() return ctx:call("get_KindID"):call("ToString") end)
                    e = { ctx = ctx, kind = okk and kind or "?" }
                end
                idx[id] = e
            end
        end
    end
    npc.index = idx
end

local function drivers_on(pup, on)
    pcall(set_ai, pup.upd, pup.go, on)
    for _, t in ipairs(T_OFF) do
        local okc, c = pcall(pup.go.call, pup.go, "getComponent(System.Type)", t)
        if okc and c then pcall(c.call, c, "set_IsEnable", on) end
    end
end

-- restore = false after a load: the objects may be gone, only forget them
local function release(id, restore)
    local pup = npc.puppets[id]
    if pup == nil then return end
    if restore then drivers_on(pup, true) end
    npc.nav[pup.go_addr] = nil
    npc.puppets[id] = nil
end
npc.release_all = function(restore)
    for id in pairs(npc.puppets) do release(id, restore) end
end

local function puppetize(id, e)
    local okg, go = pcall(e.ctx.call, e.ctx, "get_GameObject")
    local oku, upd = pcall(e.ctx.call, e.ctx, "get_CharacterUpdaterBase")
    if not (okg and go and oku and upd) then return nil end
    local pup = { go = go, upd = upd, kind = e.kind, ctx_addr = e.ctx:get_address(), go_addr = go:get_address() }
    drivers_on(pup, false)
    npc.puppets[id] = pup
    return pup
end

-- host: our NPCs to everyone in this chapter -----------------------------------------------------
local function send_npcs(t_now)
    if t_now < npc.next_send then return end
    npc.next_send = t_now + 1 / math.max(1, cfg.enemy_hz)
    local cut = in_cutscene() and NF_CUT or 0
    for id, e in pairs(npc.index) do
        local ok_sp, is_sp = pcall(e.ctx.call, e.ctx, "get_IsSpawn")
        if not npc.runs(id) then ok_sp = false end
        local ok_g, go = pcall(e.ctx.call, e.ctx, "get_GameObject")
        if ok_sp and is_sp and ok_g and go then
            local ok_t, pos, rot = pcall(function()
                local tr = go:call("get_Transform")
                return tr:call("get_Position"), tr:call("get_Rotation")
            end)
            if ok_t and pos and rot then
                local ns = go:call("getComponent(System.Type)", T_NS)
                local ok_st, nst = pcall(function() return ns and ns:call("get_State") end)
                local ok_dv, dv = pcall(function() return ns and ns:get_field("<DirectionVector>k__BackingField") end)
                nst = ok_st and type(nst) == "number" and nst or 0
                dv = ok_dv and dv or nil
                local jt = joints_of(go, e.kind)
                local jq, skel = {}, ""
                if jt then
                    local ok_jq, hip = pcall(function()
                        for _, j in ipairs(jt.list) do pack_quat(j:call("get_LocalRotation"), jq) end
                        return jt.hip and jt.hip:call("get_LocalPosition")
                    end)
                    hip = ok_jq and hip or Vector3f.new(0, 0, 0)
                    if ok_jq and #jq == #jt.list * 4 then
                        skel = string.pack("<I4fffB", jt.hash, hip.x, hip.y, hip.z, #jt.list)
                            .. string.pack("<" .. string.rep("h", #jq), table.unpack(jq))
                    end
                end
                local q = {}
                pack_quat(rot, q)
                local msg = string.pack(NPC_HEAD, MSG.NPC, me.chapter, id, t_now, cut | (skel ~= "" and NF_POSE or 0),
                    pos.x, pos.y, pos.z, q[1], q[2], q[3], q[4], nst & 0xFF, dv and q16(dv.x) or 0, dv and q16(dv.z) or 0)
                    .. skel
                for pid in pairs(foes.chapter_peers) do
                    local n = net.send(msg, false, CH_ENEMY, pid)
                    stats.tx, stats.tx_bytes = stats.tx + n, stats.tx_bytes + #msg * n
                end
                npc.stats.sent = npc.stats.sent + 1
            end
        end
    end
end

-- guest: what the host sends ---------------------------------------------------------------------
local function read_npc(data)
    local s = {}
    local _, x, y, z, qx, qy, qz, qw, dx, dz, pos
    _, s.chapter, s.id, s.t, s.flags, x, y, z, qx, qy, qz, qw, s.nav, dx, dz, pos = string.unpack(NPC_HEAD, data)
    s.pos, s.rot = Vector3f.new(x, y, z), unpack_quat(qx, qy, qz, qw)
    s.dv = Vector3f.new(dx / 32767, 0, dz / 32767)
    if s.flags & NF_POSE ~= 0 and pos <= #data then
        local n
        s.hash, x, y, z, n, pos = string.unpack("<I4fffB", data, pos)
        s.hip, s.j = Vector3f.new(x, y, z), {}
        for i = 1, n do
            qx, qy, qz, qw, pos = string.unpack("<hhhh", data, pos)
            s.j[i] = unpack_quat(qx, qy, qz, qw)
        end
    end
    return s
end

npc.recv = function(from, data, t_now)
    if not foes.chapter_peers[from] then return end
    local ok, s = pcall(read_npc, data)
    if ok then s.chapter = ext.alias(from, s.chapter) end -- (mod68)
    if not ok or s.chapter ~= me.chapter or npc.runs(s.id) then return end
    local st = npc.states[s.id]
    if st == nil then
        st = { snaps = {}, last = 0 }
        npc.states[s.id] = st
    end
    st.last, st.chapter, st.owner_id, st.flags = t_now, s.chapter, from, s.flags
    npc.stats.recv = npc.stats.recv + 1
    local snaps = st.snaps
    if #snaps > 0 and s.t <= snaps[#snaps].t then return end
    snaps[#snaps + 1] = s
    while #snaps > 8 do table.remove(snaps, 1) end
end

-- do we run this NPC? the lobby owner runs those nobody else was given
npc.runs = function(id)
    if npc.owner_chapter ~= me.chapter then
        npc.owner, npc.mine, npc.owner_chapter = {}, {}, me.chapter
    end
    if foes.arbiter then
        local o = npc.owner[id]
        return o == nil or o == "HOST" or foes.chapter_peers[o] == nil
    end
    return npc.mine[id] == true
end

-- lobby owner: each NPC to the nearest player, sent to everyone in the chapter
local function npc_arbitrate(t_now)
    if t_now < npc.next_arbitrate then return end
    npc.next_arbitrate = t_now + 0.5
    if in_cutscene() or foes.scene_hold() then return end
    local ok_my, my = pcall(function() return me.go:call("get_Transform"):call("get_Position") end)
    if not ok_my or my == nil then return end
    local me_down = me.down == true or me.dead == true
    local st_net = session.status
    local my_id = st_net and st_net.me or ""
    local list = {}
    for id, e in pairs(npc.index) do
        local ok_g, go = pcall(e.ctx.call, e.ctx, "get_GameObject")
        local ok_p, pos = pcall(function() return go:call("get_Transform"):call("get_Position") end)
        local ok_sp, sp = pcall(e.ctx.call, e.ctx, "get_IsSpawn")
        if ok_g and go and ok_p and pos and ok_sp and sp then
            local pup = npc.puppets[id]
            if pup and pup.pos then pos = pup.pos end
            local cur = npc.owner[id] or "HOST"
            if cur ~= "HOST" and foes.chapter_peers[cur] == nil then cur = "HOST" end
            local dist = {}
            dist.HOST = (not me_down) and (pos - my):length() or 1e9
            for pid, p in pairs(foes.chapter_peers) do
                local s = #p.snaps > 0 and p.snaps[#p.snaps]
                local down = ((p.flags or 0) & (FLAG_DOWN | 1024)) ~= 0
                dist[pid] = (s and not down) and (pos - s.pos):length() or 1e9
            end
            local best, best_d = cur, dist[cur] or 1e9
            for who, d in pairs(dist) do
                if d + 3.0 < best_d then best, best_d = who, d end
            end
            if best ~= cur then npc.stats.handovers = (npc.stats.handovers or 0) + 1 end
            npc.owner[id] = best
            list[#list + 1] = string.pack("<s1s1", id, best == "HOST" and my_id or best)
        end
    end
    if #list == 0 then return end
    local msg = string.pack("<Bs1B", MSG.NPC_OWNERS, me.chapter, #list) .. table.concat(list)
    for pid in pairs(foes.chapter_peers) do net.send(msg, false, CH_ENEMY, pid) end
end

-- a guest: who runs which NPC
npc.recv_owners = function(from, data)
    local st_net = session.status
    if foes.arbiter or st_net == nil or from ~= st_net.owner then return end
    local _, chapter, n, pos = string.unpack("<Bs1B", data)
    if chapter ~= me.chapter then return end
    npc.runs("") -- resets on a new chapter
    for _ = 1, n do
        local id, who
        id, who, pos = string.unpack("<s1s1", data, pos)
        local was = npc.mine[id] == true
        npc.mine[id] = who == st_net.me
        if npc.mine[id] and not was then npc.stats.handovers = (npc.stats.handovers or 0) + 1 end
    end
end

-- true for a GameObject that is one of our puppets (ext.npc_doors_late leaves those alone)
npc.is_puppet = function(go)
    if next(npc.nav) == nil then return false end
    local ok, a = pcall(go.get_address, go)
    return ok and npc.nav[a] == true
end

-- true when one of our puppets stands within 2.5 m of a door (world's door drive holds it open then)
npc.near_door = function(d)
    if next(npc.puppets) == nil then return false end
    local ok, dp = pcall(function() return d:call("get_GameObject"):call("get_Transform"):call("get_Position") end)
    if not ok or dp == nil then return false end
    for _, pup in pairs(npc.puppets) do
        local p = pup.pos
        if p and math.abs(p.y - dp.y) < 1.5 and (p.x - dp.x) ^ 2 + (p.z - dp.z) ^ 2 < 6.25 then return true end
    end
    return false
end

-- before animation: puppets on / off, warped to the host's place
npc.tick = function(t_now)
    if not sharing() or me.go == nil then
        if next(npc.puppets) ~= nil then npc.release_all(me.go ~= nil) end
        if not sharing() then npc.states = {} end
        return
    end
    if npc.index_chapter ~= me.chapter then
        npc.release_all(false)
        npc.states = {}
    end
    refresh(t_now)
    local cut = in_cutscene() or foes.scene_hold() -- (mod55) also one about to begin: Emily is in it
    local cm = character_manager()
    local count = 0
    for id, e in pairs(npc.index) do
        local st = npc.states[id]
        local pup = npc.puppets[id]
        local ok_g, go = pcall(e.ctx.call, e.ctx, "get_GameObject")
        if pup and (not ok_g or go == nil or pup.ctx_addr ~= e.ctx:get_address() or go:get_address() ~= pup.go_addr) then
            release(id, false) -- a new object (a load): the old one is gone
            pup = nil
        end
        local ok_sp, spawned = pcall(e.ctx.call, e.ctx, "get_IsSpawn")
        -- ours now: our AI takes over from where the last owner had it
        if npc.runs(id) then npc.states[id], st = nil, nil end
        local live = st ~= nil and #st.snaps > 0 and t_now - st.last < 2.0 and st.chapter == me.chapter
            and ok_sp and spawned and not cut and st.flags & NF_CUT == 0
        if live and pup == nil then
            pup = puppetize(id, e)
        elseif not live and pup then
            release(id, true)
            pup = nil
        end
        if pup then
            count = count + 1
            local a, b, f = sample(st.snaps, peer_render_time(t_now, st.owner_id) or st.snaps[#st.snaps].t)
            local pos = a.pos + (b.pos - a.pos) * f
            pup.snap = (f >= 0.5) and b or a
            npc.nav[pup.go_addr] = true
            pup.pos, pup.rot = pos, a.rot:slerp(b.rot, f)
            if cm and pcall(cm.call, cm, WARP_SIG, e.ctx:call("get_ID"), nullable_vec3(pos), nullable_quat(pup.rot)) then
                npc.stats.warps = npc.stats.warps + 1
            end
        end
    end
    for id in pairs(npc.puppets) do
        if npc.index[id] == nil then release(id, false) end
    end
    for id, st in pairs(npc.states) do
        if t_now - st.last > 10 then npc.states[id] = nil end
    end
    npc.stats.puppets = count
end

-- after animation: the host sends; a guest poses its puppets from the host's skeleton
npc.late = function(t_now)
    if not sharing() or me.go == nil then return end
    refresh(t_now)
    if foes.arbiter then npc_arbitrate(t_now) end
    send_npcs(t_now)
    for _, pup in pairs(npc.puppets) do
        -- held at the host's place after animation too: an event motion of our own game plays with its
        -- root in the world and puts the NPC back where our story left it each frame, past the warp
        -- (FF_01, stand: the guest's cp_E700 stayed up the stairs in its motion 1100 while the host's
        -- stood by the players in 1300)
        if pup.pos then
            pcall(function()
                local tr = pup.go:call("get_Transform")
                tr:call("set_Position", pup.pos)
                if pup.rot then tr:call("set_Rotation", pup.rot) end
            end)
        end
        local s = pup.snap
        if s and s.j then
            local jt = joints_of(pup.go, pup.kind)
            if jt and jt.hash == s.hash and #jt.list == #s.j then
                pcall(function()
                    for i, j in ipairs(jt.list) do j:call("set_LocalRotation", s.j[i]) end
                    if jt.hip and s.hip then jt.hip:call("set_LocalPosition", s.hip) end
                end)
                npc.stats.posed = npc.stats.posed + 1
            end
        end
    end
end
end)()


-- (mod68) Two parts of one loaded world. An elevator may take the player from one chapter folder to the next with
-- no load (Chap4_1020 -> Chap4_20, 2026-12-25): the partner's game stayed in the first, everything sent from the
-- other folder was dropped here (the very steps that move the elevator), and after 20 s the guest was sent
-- there through a load screen. p.seam: the partner's folder changed with no gap and no jump in their place.
ext.seam = function(p)
    local m = p and p.seam
    if m == nil or m.from ~= me.chapter or m.to ~= p.folder or me.go == nil then return nil end
    return m
end
-- next to a partner who went on that way (true: asked for)
ext.seam_warp = function(p)
    local m, s = ext.seam(p), p.snaps[#p.snaps]
    if m == nil or s == nil or now() - (p.last or 0) > 1.5 or (p.flags or 0) & (512 | FLAG_DOWN | FLAG_GRABBED) ~= 0 then return false end
    if in_cutscene() or ext.own_busy() then return false end
    if (s.pos - me.go:call("get_Transform"):call("get_Position")):length() < 3 then return false end
    say("%s went on: taking you along", p.name or "your partner")
    ext.dbg("elevator: %s -> %s with the partner", m.from, m.to)
    return ext.warp_to(s.pos, s.rot)
end

-- (mod68) Elevators, together. The floor asked for went to the partner's game with the gimmick's data: its cabin
-- left without its player. When a cabin moves here with our player on it, the partner within 30 m is put
-- into their own copy of it, at the same spot of the cabin; when it has stopped, if they aren't there, next to us.
-- Told by the movement alone (something of the elevator and our player rise or sink by the same amount).
;(function()
local TYPES = { "app.GmElevator", "app.GmMotionElevator" }
local E = { list = {}, list_t = 0, next = 0, ride = nil, asked = nil, invited = {}, wait = nil, RANGE = 30 }
ext.elev = E
local T_CORE = sdk.typeof("app.GimmickCore")

local function my_pos() return me.go:call("get_Transform"):call("get_Position") end
local function field(o, n)
    local ok, v = pcall(function() return o:get_field(n) end)
    if ok then return v end
end
-- what may be the cabin: things with a position, in the same order in both games
local function movers(c, tname)
    local out = {}
    local function add(x) if x ~= nil and #out < 60 then out[#out + 1] = x end end
    if tname == "app.GmElevator" then add(field(c, "_ControlTransform")) end
    local go = field(c, "_MotionObj") or c:call("get_GameObject")
    pcall(function()
        local tr = go:call("get_Transform")
        add(tr)
        for _, j in ipairs(tr:call("get_Joints"):get_elements()) do add(j) end
    end)
    return out
end
local function refresh(t)
    if t < E.list_t and E.chapter == me.chapter then return end
    E.list_t, E.chapter = t + 5, me.chapter
    local old, list = E.list, {}
    for _, tn in ipairs(TYPES) do
        local okc, comps = pcall(world.scene_components, sdk.typeof(tn))
        for _, c in ipairs(okc and comps or {}) do
            local ok, id = pcall(function()
                return c:call("get_GameObject"):call("getComponent(System.Type)", T_CORE):call("get_ContextID"):call("ToString")
            end)
            if ok and id and not id:find("^00000000%-0000") then
                local o = old[id]
                list[id] = o and o.addr == c:get_address() and o
                    or { id = id, c = c, tn = tn, addr = c:get_address(), m = movers(c, tn), base = {}, at = {}, still = t }
            end
        end
    end
    E.list = list
end
E.reset = function() E.list, E.list_t, E.ride, E.wait = {}, 0, nil, nil end

local function pos_of(x)
    local ok, p = pcall(x.call, x, "get_Position")
    return ok and p or nil
end
local function floor_of(e)
    local v = field(e.c, "_NextFloor")
    return type(v) == "number" and math.floor(v) or -1
end
-- for the log: an elevator that doesn't go
local function state_of(e)
    local d = field(e.c, "_GmElevatorData") or field(e.c, "_GmMotionElevatorData")
    local t = {}
    for _, n in ipairs({ "_CurrentFloor", "_RequestNextFloor", "_RequestDoor", "_IsLoadWait", "_IsMovingObject", "_CurrentFloorIndex", "_NextFloorIndex" }) do
        local v = d and field(d, n)
        if v ~= nil then t[#t + 1] = n:sub(2) .. "=" .. tostring(v) end
    end
    return table.concat(t, " ")
end
local function send(phase, e, k, rel)
    local p = my_pos()
    ext.send_ctrl(string.pack("<BBs1Bi4ffffff", MSG.ELEVATOR, phase, e.id, k, floor_of(e), rel.x, rel.y, rel.z, p.x, p.y, p.z))
end

local function watch(t)
    local mp = my_pos()
    for _, e in pairs(E.list) do
        local near, moving = false, false
        for k, x in ipairs(e.m) do
            local p = pos_of(x)
            if p then
                if (p - mp):length() < 15 then near = true end
                local last = e.at[k]
                e.at[k] = p.y
                if last and math.abs(p.y - last) > 0.003 then
                    moving = true
                    local b = e.base[k]
                    if b and E.ride == nil and math.abs(p.y - b[1]) > 0.25 and math.abs((mp.y - b[2]) - (p.y - b[1])) < 0.15
                        and math.sqrt((p.x - mp.x) ^ 2 + (p.z - mp.z) ^ 2) < 8 then
                        local own = not (E.asked and t - E.asked < 60)
                        E.ride = { e = e, k = k, own = own }
                        ext.dbg("elevator %s: we ride it%s (%s)", e.id:sub(1, 8), own and "" or " with the partner", state_of(e))
                        if own then send(0, e, k, mp - p) end
                    end
                else
                    e.base[k] = { p.y, mp.y }
                end
            end
        end
        if moving then e.still = t end
        if near and t >= (e.log_t or 0) then
            e.log_t = t + 1
            local s = state_of(e)
            if s ~= e.log then
                e.log = s
                ext.dbg("elevator %s %s: %s", e.id:sub(1, 8), e.tn, s)
            end
        end
    end
    local r = E.ride
    if r and t - r.e.still > 1 then
        E.ride, E.asked = nil, nil
        ext.dbg("elevator %s: stopped", r.e.id:sub(1, 8))
        if r.own then send(1, r.e, r.k, Vector3f.new(0, 0, 0)) end
    end
end

E.ctrl = function(from, data)
    if not cfg.elevators or not world_shared() then return end
    local _, phase, id, k, floor, rx, ry, rz, x, y, z = string.unpack("<BBs1Bi4ffffff", data)
    local t, pos = now(), Vector3f.new(x, y, z)
    if phase == 0 then
        E.invited[from] = nil
        if me.go == nil or (pos - my_pos()):length() > E.RANGE then return end
        E.invited[from] = t
        E.wait = { phase = 0, id = id, k = k, floor = floor, rel = Vector3f.new(rx, ry, rz), till = t + 15, t = t }
    elseif E.invited[from] and t - E.invited[from] < 180 then
        E.invited[from] = nil
        E.wait = { phase = 1, pos = pos, till = t + 25, t = t }
    end
end

local function take_along(t)
    local w = E.wait
    if t > w.till then E.wait = nil return end
    if in_cutscene() or ext.own_busy() then return end
    local mp = my_pos()
    if w.phase == 1 then
        E.wait = nil
        if (w.pos - mp):length() > 5 or math.abs(w.pos.y - mp.y) > 1.5 then
            say("your partner's elevator has arrived: taking you there")
            ext.later(function() ext.warp_to(w.pos, me.go and me.go:call("get_Transform"):call("get_Rotation")) end)
        end
        return
    end
    -- no such elevator loaded here: next to them once it has arrived
    local e = E.list[w.id]
    local cabin = e and e.m[w.k] and pos_of(e.m[w.k])
    if cabin == nil then return end
    if not w.aboard then
        w.aboard, E.asked = true, t
        local d = cabin + w.rel - mp
        if math.sqrt(d.x * d.x + d.z * d.z) > 1.2 or math.abs(d.y) > 1.0 then
            say("your partner took the elevator: you go along")
            ext.later(function()
                local p = me.go and pos_of(e.m[w.k])
                if p then ext.warp_to(p + w.rel + Vector3f.new(0, 0.05, 0), me.go:call("get_Transform"):call("get_Rotation")) end
            end)
        end
    elseif t - w.t > 1.5 then
        E.wait = nil
        -- ours hasn't left by itself: the same floor is asked for
        if t - e.still > 1 and w.floor >= 0 and e.tn == "app.GmElevator" then
            ext.dbg("elevator %s: ours stood still, asked for floor %d (%s)", e.id:sub(1, 8), w.floor, state_of(e))
            ext.later(function()
                local d = field(e.c, "_GmElevatorData")
                if d and field(d, "_CurrentFloor") ~= w.floor then
                    pcall(d.call, d, "set_RequestNextFloor", w.floor)
                    pcall(d.call, d, "onDirty")
                end
            end)
        end
    end
end

E.tick = function(t)
    if t < E.next then return end
    E.next = t + 1 / 15
    if me.go == nil or not cfg.elevators or not world_shared() then return end
    if now() - (me.loaded_at or 0) > 3 then
        refresh(t)
        watch(t)
        if E.wait then take_along(t) end
    end
    -- arrived in the partner's chapter through a jump: it starts at the chapter's beginning, they're further on
    if ext.jumped and t - ext.jumped > 240 then ext.jumped = nil end
    if ext.jumped and (me.world_t or 0) >= ext.jumped - 1 and t - (me.loaded_at or 0) > 5 and ext.settled() and not in_cutscene() and not ext.player_busy() then
        for _, p in pairs(peers) do
            local s = p.snaps[#p.snaps]
            if ext.jumped and s and p.chapter == me.chapter and t - (p.last or 0) < 1.5
                and (p.flags or 0) & (512 | FLAG_DOWN | FLAG_GRABBED | FLAG_CUTSCENE) == 0 then
                ext.jumped = nil
                if (s.pos - my_pos()):length() > 15 then
                    say("taking you to %s", p.name or "your partner")
                    ext.warp_to(s.pos, s.rot)
                end
            end
        end
    end
    -- a partner standing still who's now in the next part of the world: an elevator or a scene took them
    for _, p in pairs(peers) do
        local m = ext.seam(p)
        if m and m.still and m.tries < 3 and t - m.t > 1.5 and t - m.t < 90 and t >= m.at then
            m.at = t + 1
            if ext.seam_warp(p) then m.tries, m.at = m.tries + 1, t + 8 end
        end
    end
end
end)()

-- Teleport our player 1 m behind the host / nearest partner (same chapter preferred), like walking up to them.
local function partner_to_follow()
    local owner_id = session.status and session.status.owner or ""
    local hp = owner_id ~= "" and peers[owner_id]
    if hp and hp.id ~= LOOPBACK_ID and #hp.snaps > 0 and hp.chapter == me.chapter then return hp end
    local best, best_d
    local my = me.go and me.go:call("get_Transform"):call("get_Position")
    for id, p in pairs(peers) do
        if id ~= LOOPBACK_ID and #p.snaps > 0 and p.chapter == me.chapter then
            local d = my and (p.snaps[#p.snaps].pos - my):length() or 0
            if best == nil or d < best_d then best, best_d = p, d end
        end
    end
    if best then return best end
    if hp and hp.id ~= LOOPBACK_ID and #hp.snaps > 0 then return hp end
    for id, p in pairs(peers) do
        if id ~= LOOPBACK_ID and #p.snaps > 0 then return p end
    end
    local echo = peers[LOOPBACK_ID]
    return echo and #echo.snaps > 0 and echo or nil
end

-- (mod23) to a given spot (a partner's, kept when its cutscene started)
ext.warp_to = function(pos, rot)
    if me.pc == nil or pos == nil then return false end
    local cm = character_manager()
    if cm == nil then return false end
    return pcall(cm.call, cm, WARP_SIG, me.pc:call("get_ID"), nullable_vec3(pos), nullable_quat(rot or Quaternion.new(1, 0, 0, 0)))
end

local function teleport_to_partner()
    local p = partner_to_follow()
    if p == nil or me.pc == nil then return "no partner to go to" end
    if p.chapter ~= me.chapter then return "your partner is in " .. p.chapter end
    local s = p.snaps[#p.snaps]
    -- not to a partner whose game isn't sending a live player standing somewhere (dead, a game over,
    -- loading, off the ground): a host that came to next to a guest on their game-over screen fell
    -- through the map to where that guest's last pose was, and the guest then loaded the host's world
    -- down there too
    if now() - (p.last or 0) > 1.5 or (p.flags or 0) & 512 ~= 0 then -- 512: off the ground
        return "your partner isn't standing anywhere right now"
    end
    local pos = s.pos + s.rot * Vector3f.new(0, 0, -1.0)
    local cm = character_manager()
    local ok = pcall(cm.call, cm, WARP_SIG, me.pc:call("get_ID"), nullable_vec3(pos), nullable_quat(s.rot))
    return ok and ("went to " .. p.name) or "couldn't move you"
end
-------------------------------------------------------------------------------------------------
-- out of the world
-------------------------------------------------------------------------------------------------
-- The spots our player stood on (its CharacterController touching something, and not moving down
-- fast: get_Ground and get_NumGroundContactPoints stay false / 0 here even standing, while
-- get_NumContactPrimitives is 1 standing and 0 falling), per chapter and kept across loads and game
-- overs (the player object changes, the chapter doesn't). Off the ground 40 m below where the fall
-- began, outside a cutscene, we're out of the world: back to a spot from 3 s before it (a spot just
-- before can be the ledge it began on: a guest warped past a wall went back there four times), or,
-- with none, next to a partner who stands somewhere. Off the ground at all, the partner is told (flag 512), so nobody's game
-- sends them to us then.
;(function()
local T_CC = sdk.typeof("via.physics.CharacterController")
local OUT_OF_WORLD = 40
local ground = { by_chapter = {}, t = 0, cc = nil, cc_go = 0, back_t = 0, since = nil, fall_from = nil, backs = {} }
ext.ground = ground
local SPOTS, STEADY, OLDER = 12, 1.0, 3.0

-- standing spots of this chapter, newest last (one every 0.5 s while standing steadily for 1 s:
-- a touch of a ledge on the way down isn't one)
local function remember(t_now, p)
    local list = ground.by_chapter[me.chapter]
    if list == nil then list = {} ground.by_chapter[me.chapter] = list end
    local last = list[#list]
    if last and t_now - last.t < 0.5 then return end
    list[#list + 1] = { t = t_now, pos = Vector3f.new(p.x, p.y, p.z) }
    if #list > SPOTS then table.remove(list, 1) end
end

-- the spot to go back to: one from before the fall began, 3 s earlier than it at least (the oldest
-- kept if none is); a second fall out of the world within 20 s goes back further
local function spot_before(t_from)
    local list = ground.by_chapter[me.chapter]
    if list == nil or #list == 0 then return nil end
    local recent = 0
    for _, t in ipairs(ground.backs) do if t_from - t < 20 then recent = recent + 1 end end
    local cut = t_from - OLDER * (1 + recent * 3)
    for i = #list, 1, -1 do
        if list[i].t <= cut then return list[i].pos end
    end
    return list[1].pos
end

ext.ground_tick = function(t_now)
    if me.go == nil or t_now < ground.t then return end
    ground.t = t_now + 0.25
    if in_cutscene() then
        me.falling, ground.since = false, nil
        return
    end
    if ground.cc_go ~= me.go_addr then
        ground.cc, ground.cc_go = me.go:call("getComponent(System.Type)", T_CC), me.go_addr
        ground.since, ground.fall_from = nil, nil
    end
    local p = me.go:call("get_Transform"):call("get_Position")
    local okg, contacts = pcall(ground.cc.call, ground.cc, "get_NumContactPrimitives")
    local vy = ground.last_y and ground.last_t and (p.y - ground.last_y) / math.max(0.05, t_now - ground.last_t) or 0
    ground.last_y, ground.last_t = p.y, t_now
    if okg and contacts and contacts > 0 and vy > -3 then
        ground.since = ground.since or t_now
        ground.fall_from = nil
        me.falling = false
        if t_now - ground.since >= STEADY then remember(t_now, p) end
        return
    end
    ground.since = nil
    ground.fall_from = ground.fall_from or { t = t_now, y = p.y }
    me.falling = true
    if t_now < ground.back_t then return end
    local target
    local list = ground.by_chapter[me.chapter]
    local ref = list and list[#list] and list[#list].pos
    if ref and p.y < math.min(ref.y, ground.fall_from.y) - OUT_OF_WORLD then
        target = spot_before(ground.fall_from.t)
    elseif ref == nil and p.y < -OUT_OF_WORLD - 60 then
        local pt = partner_to_follow()
        local s = pt and pt.snaps[#pt.snaps]
        if s and pt.chapter == me.chapter and t_now - (pt.last or 0) < 1.5 and (pt.flags or 0) & 512 == 0 then -- on the ground
            target = s.pos
        end
    end
    if target == nil then return end
    ground.back_t = t_now + 3
    ground.backs[#ground.backs + 1] = t_now
    if #ground.backs > 4 then table.remove(ground.backs, 1) end
    local to = Vector3f.new(target.x, target.y + 0.3, target.z)
    ext.later(function()
        local cm = character_manager()
        -- (a warp needs both: with no rotation given it doesn't move the player)
        local rot = me.go and me.go:call("get_Transform"):call("get_Rotation")
        if cm and me.pc and rot then pcall(cm.call, cm, WARP_SIG, me.pc:call("get_ID"), nullable_vec3(to), nullable_quat(rot)) end
    end)
    say("you fell out of the world: back where you stood")
end
end)()


-------------------------------------------------------------------------------------------------
-- shared gimmick states: locks, puzzles, switches, used keys, solved locks...
-------------------------------------------------------------------------------------------------
-- Every gimmick (app.GimmickContext, ~700 per chapter) keeps its state in typed StructureData
-- objects; app.structure.GmBaseData has the common progress fields (_IsLock, _IsDone,
-- _IsInteracted, _IsOperable, _ProgressIndex...). We scan the contexts a slice per frame and
-- fingerprint their logical fields (bools and integers; positions, rates and map-icon data are left
-- out). A change is sent to the partner, whose game writes the fields straight into that context's
-- live StructureData objects (the very objects the running gimmick reads: a switch moves to the new
-- position, a lock's data opens). store()/restore() would swap in copies the running gimmick never
-- sees. A gimmick that isn't loaded there picks the state up when its area loads. Doors are left to
-- the door pushes above.
-- Locks opened, keys and items used: the interact triggers a lock (GmLockV2) unlocks on (its
-- _UnlockParams: "UseKeyItem_Success", or "TurnOff" sent at the end of the key scene...) and the
-- KeyItemInventory success triggers ("UseKeyItem_Success...", "UseKeyItem_Use...") are fired on the
-- partner's copy of that gimmick too (InteractTrigger.onProcessEvent): the gimmick runs its own
-- reaction (the lock opens, the slot takes the item) with no player action there. Player input
-- triggers ("Interact"...) are never replayed.
-- Puzzles that hand out their result in the solver's own scene (a safe or a container opened, with the
-- items inside): when the partner's data says one got done, ours is finished the game's way too
-- (GmSafe / GmContainer.forceOpen: it opens and drops its own copy of the items). Collectibles
-- (GmFragileSymbol: breakable symbols counted for achievements) are each player's own: not shared.
-- All of this is applied inside the game's GUI update (see the item box section). On joining, the
-- lobby owner sends every gimmick's state once. The gimmick global bit flags are OR-ed.
local gim, gimmicks_late
do
local GIMMICK_SKIP_TYPES = {
    ["app.structure.PostureData"] = true,
    ["app.structure.StaySectionData"] = true,
    ["app.structure.GmMapIconStatusV2"] = true,
}
local GIMMICK_PER_FRAME = 60
local T_BOOL, T_INT = 1, 2
local LOCAL_GIMMICK_STRUCTS = {
    ["app.structure.GmFragileSymbolData"] = true, -- collectibles: each player breaks their own
    ["app.Gm99_086Data"] = true, -- Leon's cursed chainsaw pickup/drop state: keep local so it never vanishes/breaks
}
local TYPE_GM99_086 = sdk.typeof("app.Gm99_086")
local T_BASE_DATA = "app.structure.GmBaseData"
local FINISHERS = { { sdk.typeof("app.GmSafe"), "forceOpen" }, { sdk.typeof("app.GmContainer"), "forceOpen" } }

gim = {
    double_door_type = sdk.typeof("app.GmDoubleDoorV3"),
    -- settings store() leaves out of its copy (there they read 0 / false): never sent, never written.
    -- Sent, they set the partner's lock to "0 keys needed" and their switches and motions to 0 positions.
    unsaved = {
        ["app.structure.GmLockData._MaxUnlockCount"] = true,
        ["app.structure.GmMotionData._IndexCount"] = true,
        ["app.structure.GmSwitchData._IndexCount"] = true,
        ["app.structure.GmDoorData._IsDoubleDoorClose"] = true,
        ["app.structure.GmDoorData._ActionRate"] = true,
        ["app.structure.GmDoorData._TargetRate"] = true,
        ["app.structure.GmDoorData._IsWarp"] = true,
        ["app.structure.GmDoorData._IsAutoClose"] = true,
        -- an event's hold on a door (it follows the event's motion and can't be pushed): each game's own
        -- event sets it and lets go of it. Sent, a guest's opening event held the host's doors for good
        ["app.structure.GmDoorData._IsConstMode"] = true,
        ["app.structure.GmDoorData._IsMotionFollowMode"] = true,
        ["app.structure.GmElevatorButtonData._IsButtonInteractable"] = true,
        ["app.structure.GmSafeData._PlaceIDHash"] = true,
        ["app.structure.GmContainerData._PlaceIDHash"] = true,
        ["app.structure.GmFragileSymbolData._PlaceIDHash"] = true,
    },
    lock_data = { "app.structure.GmLockData", sdk.typeof("app.structure.GmLockData") },
    -- puzzles whose running copy reads its data only when it starts (as after a load): when the partner's
    -- data is ahead of ours, ours is started again from that data, re-reads it ("assign") or reforms itself.
    -- { component, data type, data field, runtime field (nil: once per chapter), method, lowest number };
    -- a true data field catches up a false runtime one, a number (from the lowest on) any other number
    catch_up = {
        -- coin lockers: the glass door opens and the remaining-coin counter updates as coins go in
        { sdk.typeof("app.Gm02_032"), "app.structure.Gm02_032Data", "_Unlock", "_Unlock", "onStart" },
        { sdk.typeof("app.Gm02_032"), "app.structure.Gm02_032Data", "_LeftUsageCount", "_LeftUsageCount", "onStart" },
        -- the safe with the sun quartz: its door opens
        { sdk.typeof("app.Gm99_102"), "app.structure.Gm99_102Data", "_Success", nil, "reformOpenState" },
        -- the pencil rubbing: the notebook opens shaded, with the note
        { sdk.typeof("app.Gm99_108"), "app.structure.Gm99_108Data", "_Success", "_Success", "assign" },
        -- the sun / moon / star door: the emblems put in show in its window
        { sdk.typeof("app.Gm02_016"), "app.structure.Gm02_016Data", "_SetType", "_SetType", "onStart" },
        -- the talking pilot in the hospital: dead (Dead 5, DeadCrash 6) once shot dead there
        { sdk.typeof("app.Gm99_099"), "app.structure.Gm99_099Data", "_State", "_State", "onStart", 5 },
    },
    caught = {},          -- context id -> caught up already (catch_up entries with no runtime field)
    fields = {},          -- structure type name -> { {name, tag}, ... } (logical fields only)
    sig = {},             -- context id -> last known fingerprint
    sent_at = {},         -- context id -> last send time (rate limit)
    applied_at = {},      -- context id -> when we applied the partner's state (our game's rewrite isn't news)
    hold = {},            -- context id -> until when the partner's data for it waits (a lock taking an unlock)
    -- (mod66) context id -> how many fields it had; its progress; true: it went back on purpose here;
    -- true: its state is the partner's; the partner's state taken by the sync check, and how often
    shape = {}, prog = {}, back = {}, theirs = {}, took = {},
    used = {}, half_tried = {}, -- (mod70) context id -> when it was used and isn't done; finished by us already
    cursor = 1, contexts = nil, contexts_t = 0, chapter = "",
    full_pending = nil,   -- list of context ids still to send in the initial full sync (lobby owner)
    full_done_for = nil,  -- peer id we did the full sync for
    flags_sent = { -1, -1 },
    out = {},
    applying = false,
    queue = {},           -- the partner's messages, applied in the GUI update
    triggers = { by_addr = {}, by_key = {}, t = 0, chapter = "", forced = 0 },
    trigger_applying = false,
    trig_sent = {},       -- "context id|trigger" -> when we sent it
    stats = { sent = 0, applied = 0, live_sent = 0, live_applied = 0 },
}

local function gimmick_manager()
    return sdk.get_managed_singleton("app.GimmickManager")
end

local function logical_fields(obj)
    local td = obj:get_type_definition()
    local tname = td:get_full_name()
    local f = gim.fields[tname]
    if f then return tname, f end
    f = {}
    if not GIMMICK_SKIP_TYPES[tname] and not tname:find("MapIcon", 1, true) then
        local t = td
        while t and t:get_full_name() ~= "app.StructureData" and t:get_full_name() ~= "System.Object" do
            for _, fl in ipairs(t:get_fields()) do
                if not fl:is_static() and not gim.unsaved[tname .. "." .. fl:get_name()] then
                    local ft = fl:get_type()
                    local fname = ft:get_full_name()
                    if fname == "System.Boolean" then
                        f[#f + 1] = { fl:get_name(), T_BOOL }
                    elseif fname == "System.Int32" or fname == "System.UInt32" or fname == "System.Int16"
                        or fname == "System.UInt16" or fname == "System.Byte" or fname == "System.SByte"
                        or (ft:is_enum()) then
                        f[#f + 1] = { fl:get_name(), T_INT }
                    end
                end
            end
            t = t:get_parent_type()
        end
    end
    gim.fields[tname] = f
    return tname, f
end

-- { {type, field, tag, value}, ... } of a context's live state, and its fingerprint
local function gimmick_state(gc)
    local save = gc:call("store")
    local arr = save and save:get_field("_StructureDatas")
    local entries, parts = {}, {}
    local list = elements(arr)
    if list == nil then error("unreadable") end -- skipped this time, not taken for a change
    for _, x in ipairs(list) do
        local tname, fields = logical_fields(x)
        -- an open coin locker adds to its lock's count every frame: counted up to what the lock needs,
        -- or it would be sent twice a second for good
        local cap
        if tname == gim.lock_data[1] then
            local okc, live = pcall(function() return gc:call("get_SDC"):call("getStructureData(System.Type)", gim.lock_data[2]) end)
            cap = okc and live and live:get_field("_MaxUnlockCount")
        end
        for _, fd in ipairs(fields) do
            local ok, v = pcall(x.get_field, x, fd[1])
            if ok and v ~= nil then
                local num = fd[2] == T_BOOL and (v and 1 or 0) or (type(v) == "number" and math.floor(v) or 0)
                if cap and cap > 0 and num > cap and fd[1] == "_UnlockCount" then num = cap end
                entries[#entries + 1] = { tname, fd[1], fd[2], num }
                parts[#parts + 1] = num
            end
        end
    end
    return entries, table.concat(parts, ",")
end

local function context_id(gc)
    local id = gim.ids and gim.ids[gc:get_address()]
    if id then return id end
    local ok, s = pcall(function() return gc:call("get_ContextID"):call("ToString") end)
    return ok and s or nil
end

local function gimmick_contexts(t_now)
    if gim.contexts == nil or t_now >= gim.contexts_t or gim.chapter ~= me.chapter then
        local gm = gimmick_manager()
        local arr = gm and gm:get_field("_GimmickContextCache")
        gim.contexts = elements(arr) or gim.contexts or {}
        gim.contexts_t, gim.chapter = t_now + 10, me.chapter
        gim.ids, gim.by_id = {}, {}
        for _, gc in ipairs(gim.contexts) do
            local ok, id = pcall(function() return gc:call("get_ContextID"):call("ToString") end)
            if ok and id then gim.ids[gc:get_address()], gim.by_id[id] = id, gc end
        end
        if gim.cursor > #gim.contexts then gim.cursor = 1 end
    end
    return gim.contexts
end

-- (mod17) the gimmicks next to our player (5 m) with their lock state, and one put back to locked: an
-- item put in while the partner's story moved the flow on opened the door, but the scene the game plays
-- for it never came. Locked again, the item goes in again and the game plays it its own way.
ext.near_gimmicks = function()
    local out = {}
    if me.go == nil then return out end
    local mp = me.go:call("get_Transform"):call("get_Position")
    for _, gc in ipairs(gimmick_contexts(now())) do
        pcall(function()
            local body = gc:call("get_BodyGameObject")
            if body == nil then return end
            local pos = body:call("get_Transform"):call("get_Position")
            local d = (pos - mp):length()
            if d > 5 then return end
            local e = { gc = gc, id = context_id(gc), name = body:call("get_Name"), dist = d, fields = {} }
            local okk, kind = pcall(function() return gc:get_type_definition():get_name() end)
            e.kind = okk and kind or "?"
            local okb, bt = pcall(function()
                local door = body:call("getComponent(System.Type)", sdk.typeof("app.GmDoorV3"))
                local dbl = body:call("getComponent(System.Type)", sdk.typeof("app.GmDoubleDoorV3"))
                return (door or dbl) and "DOOR" or nil
            end)
            e.door = okb and bt == "DOOR"
            local list = gc:call("get_SDC"):get_field("_Structures")
            for i = 0, (list and list:call("get_Count") or 0) - 1 do
                local x = list:call("get_Item", i)
                local tn = x and x:get_type_definition():get_full_name() or ""
                if tn == T_BASE_DATA or tn:find("LockData", 1, true) then
                    for _, f in ipairs({ "_IsDone", "_IsLock", "_IsInteracted", "_UnlockCount" }) do
                        local okf, v = pcall(x.get_field, x, f)
                        if okf and v ~= nil then e.fields[#e.fields + 1] = f:sub(2) .. "=" .. tostring(v) end
                    end
                end
            end
            out[#out + 1] = e
        end)
    end
    table.sort(out, function(a, b) return a.dist < b.dist end)
    return out
end
-- (mod18) open again: what "Lock again" closed (a door closed by mistake stayed locked)
ext.unlock_gimmick = function(gc)
    local id = context_id(gc)
    local list = gc:call("get_SDC"):get_field("_Structures")
    for i = 0, (list and list:call("get_Count") or 0) - 1 do
        local x = list:call("get_Item", i)
        local tn = x and x:get_type_definition():get_full_name() or ""
        if tn == T_BASE_DATA then
            pcall(x.set_field, x, "_IsLock", false)
            pcall(x.set_field, x, "_IsDone", true)
            pcall(x.set_field, x, "_IsInteractable", true)
            pcall(x.set_field, x, "_IsOperable", true)
            pcall(x.call, x, "onDirty")
        elseif tn:find("LockData", 1, true) then
            local okc, c = pcall(x.get_field, x, "_UnlockCount")
            if okc and type(c) == "number" and c < 1 then pcall(x.set_field, x, "_UnlockCount", 1) end
            pcall(x.call, x, "onDirty")
        end
    end
    pcall(function()
        local body = gc:call("get_BodyGameObject")
        local lk = body:call("getComponent(System.Type)", sdk.typeof("app.GmLockV2"))
        if lk then lk:set_field("_IsCurrLock", false) end
    end)
    if id then gim.applied_at[id] = now() end
    ext.steps.replay_start() -- (mod70)
    gim.by_hand(id, gc, false)
    say("opened %s again (save and load if it still doesn't open)", tostring(id))
end

ext.relock_gimmick = function(gc)
    local id = context_id(gc)
    local list = gc:call("get_SDC"):get_field("_Structures")
    for i = 0, (list and list:call("get_Count") or 0) - 1 do
        local x = list:call("get_Item", i)
        local tn = x and x:get_type_definition():get_full_name() or ""
        if tn == T_BASE_DATA then
            pcall(x.set_field, x, "_IsDone", false)
            pcall(x.set_field, x, "_IsLock", true)
            pcall(x.set_field, x, "_IsInteracted", false)
            pcall(x.set_field, x, "_IsInteractable", true)
            pcall(x.set_field, x, "_IsOperable", true)
            pcall(x.call, x, "onDirty")
        elseif tn:find("LockData", 1, true) then
            pcall(x.set_field, x, "_UnlockCount", 0)
            pcall(x.call, x, "onDirty")
        end
    end
    pcall(function()
        local body = gc:call("get_BodyGameObject")
        local lk = body:call("getComponent(System.Type)", sdk.typeof("app.GmLockV2"))
        if lk then lk:set_field("_IsCurrLock", true) end
    end)
    if id then gim.applied_at[id] = now() end
    gim.by_hand(id, gc, true)
    say("put %s back to locked: save, load that save, then use the item on it again", tostring(id))
end

-- full: true (1), a whole state (joining, a repair); 2, it went back on purpose (by itself in the host's game, or
-- "Lock again"): only then a finished one is undone in the partner's game (mod66)
local function pack_gimmick(id, entries, full)
    local t = { string.pack("<Bs1s1BH", MSG_GIMMICK, me.chapter, id, full == 2 and 2 or full and 1 or 0, #entries) }
    for _, e in ipairs(entries) do t[#t + 1] = string.pack("<s1s1Bi8", e[1], e[2], e[3], e[4]) end
    return table.concat(t)
end

-- (mod66) How far a gimmick has got: the fields that only go one way (done, interacted, unlocks, not locked).
gim.no_undo = { _IsLock = "up", _IsDone = "down", _IsInteracted = "down", _UnlockCount = "down" }
gim.personal = LOCAL_GIMMICK_STRUCTS
gim.progress = function(entries)
    local p = {}
    for _, e in ipairs(entries) do
        local way = gim.no_undo[e[2]]
        if way then p[e[1] .. "." .. e[2]] = way == "up" and -e[4] or e[4] end
    end
    return p
end
gim.behind = function(a, b) -- a is short of b in something
    for k, v in pairs(b) do if a[k] ~= nil and a[k] < v then return true end end
    return false
end
gim.mark = function(id, entries, sig)
    local was, is = gim.prog[id], gim.progress(entries)
    -- (mod70) used just now (by us or the partner), for gim.half_tick
    local used, done = T_BASE_DATA .. "._IsInteracted", T_BASE_DATA .. "._IsDone"
    if is[done] == 1 then gim.used[id] = nil
    elseif was and was[used] == 0 and is[used] == 1 then gim.used[id] = now() end
    gim.sig[id], gim.shape[id], gim.prog[id] = sig, #entries, is
end
-- a state set by hand from the menu ("Lock again", "Open"): the partner's game too. It was only done here.
gim.by_hand = function(id, gc, back)
    if id == nil then return end
    gim.back[id] = back or nil
    gim.theirs[id] = nil
    local ok, entries, sig = pcall(gimmick_state, gc)
    if not ok then return end
    gim.mark(id, entries, sig)
    if world_shared() and cfg.gimmick_sync and #entries > 0 then
        gim.out[#gim.out + 1] = pack_gimmick(id, entries, back and 2 or false)
    end
end

local function gimmick_scan(t_now)
    local list = gimmick_contexts(t_now)
    local n = #list
    if n == 0 then return end
    for _ = 1, math.min(GIMMICK_PER_FRAME, n) do
        if gim.cursor > n then gim.cursor = 1 end
        local gc = list[gim.cursor]
        gim.cursor = gim.cursor + 1
        local id = gc and context_id(gc)
        if id then
            local ok, entries, sig = pcall(gimmick_state, gc)
            if ok then
                local old = gim.sig[id]
                if old ~= sig then
                    local keep = false -- true: not sent yet, a later pass sends it
                    -- a gimmick that is running here rewrites its data from its own state right after we
                    -- restore the partner's; that is not a change of ours, so it isn't sent back
                    local echo = t_now - (gim.applied_at[id] or -10) < 3
                    -- (mod66) more or fewer fields: its object was just loaded (or put away) as we came near.
                    -- That was sent as a change of ours, its starting state over the partner's solved puzzle.
                    local reshaped = gim.shape[id] ~= #entries
                    local personal = false
                    for _, e in ipairs(entries) do if LOCAL_GIMMICK_STRUCTS[e[1]] then personal = true break end end
                    if old ~= nil and not echo and not reshaped and not personal and #entries > 0 then
                        local was, is = gim.prog[id] or {}, gim.progress(entries)
                        local back, on = gim.behind(is, was), gim.behind(was, is)
                        local st = session.status
                        if back and gim.theirs[id] and t_now - (ext.own_interact_t or -100) > 10 then
                            -- (mod66) our game dropped what the partner had done here: no news for them (it
                            -- undid theirs). The sync check brings it back.
                            ext.dbg("gimmick %s went back here from the partner's state: not sent", id:sub(1, 8))
                        elseif t_now - (gim.sent_at[id] or -10) > 0.5 and #gim.out < 64 then
                            gim.sent_at[id] = t_now
                            if back then gim.back[id] = true elseif on then gim.back[id], gim.theirs[id] = nil, nil end
                            if on then gim.moved_t = t_now end -- see ext.check_late
                            gim.out[#gim.out + 1] = pack_gimmick(id, entries, back and st and st.is_host and 2 or false)
                        else
                            -- (modified build) not sent yet (twice in 0.5 s, or a full queue): kept as unsent so a
                            -- later pass sends it. It was dropped for good: leaving a puzzle changes it a few
                            -- times in a few frames, and the partner's copy stayed on the in-between state
                            -- ("in use", half done) and bugged them.
                            keep = true
                        end
                    end
                    if not keep then gim.mark(id, entries, sig) end
                end
            end
        end
    end
end


-- What a partner's game may not do to ours: lock again, undo, take back keys (gim.no_undo). A gimmick that
-- starts from its own (earlier) data sends that data as a change; the host's open locks and doors went
-- shut and stayed so in the host's save. (mod66) The same for the guest's: the host's older state undid, with
-- each sync check, the puzzles and doors the guest had done. opts (from the queue): late, it waited for
-- the gimmick to load here; take, a repair with the partner's state.
local function apply_gimmick(data, guest, opts)
    local _, chapter, id, full, n, pos = string.unpack("<Bs1s1BH", data)
    if chapter ~= me.chapter then return end
    if (gim.hold[id] or 0) > now() then return "held" end
    local want = {}
    for _ = 1, n do
        local tname, fname, tag, v
        tname, fname, tag, v, pos = string.unpack("<s1s1Bi8", data, pos)
        want[tname] = want[tname] or {}
        -- not `tag == T_BOOL and (v ~= 0) or v`: for a false that gives 0, and a 0 written into a
        -- System.Boolean field reads back true (v0.5.0 to v0.12.0: every false the partner sent came out
        -- true here: locks shut again, doors held, puzzles done)
        if tag == T_BOOL then want[tname][fname] = v ~= 0 else want[tname][fname] = v end
    end
    for k in pairs(LOCAL_GIMMICK_STRUCTS) do if want[k] then return end end
    if want[T_BASE_DATA] and want[T_BASE_DATA]._IsDone == true and gim.opening(id) then return "held" end -- (mod72)
    gimmick_contexts(now())
    local gc = gim.by_id[id]
    -- (mod12) not loaded here (the partner is in another area): kept and applied when it loads. It was
    -- dropped: a door the partner unlocked with a key stayed locked here when we got there.
    if gc == nil then return "absent", id end
    opts = opts or {}
    -- (0 is true in Lua: "not full" never was, so the host's live changes undid the guest's)
    local protect = full ~= 2 and (guest or full == 0 or opts.late or opts.take
        or now() - (me.loaded_at or 0) > 90 or now() - (me.world_t or 0) > 240) -- a whole state undoes only right after our load (joining)
    local is_door_ctx = world.doors[id] ~= nil or want["app.structure.GmDoorData"] ~= nil
        or want["app.structure.GmDoubleDoorData"] ~= nil or want["app.structure.GmSlideDoorData"] ~= nil
    local sdc = gc:call("get_SDC")
    local list = sdc and sdc:get_field("_Structures")
    local count = list and list:call("get_Count") or 0
    -- (mod66) known, but its object isn't loaded here (we're far): its data has no fields yet to write to. The
    -- partner's change was lost without a word, and the puzzle was undone for us when we got there.
    local missing = 0
    for tname in pairs(want) do missing = missing + 1 end
    for i = 0, count - 1 do
        local x = list:call("get_Item", i)
        if x and want[x:get_type_definition():get_full_name()] then missing = missing - 1 end
    end
    if count == 0 and missing > 0 then return "absent", id, count end
    local changed = false
    gim.applying = true
    -- done there, not here: a safe / container is opened the game's way first
    if want[T_BASE_DATA] and want[T_BASE_DATA]._IsDone == true then
        for i = 0, count - 1 do
            local x = list:call("get_Item", i)
            if x and x:get_type_definition():get_full_name() == T_BASE_DATA and x:get_field("_IsDone") == false then
                local body = gc:call("get_BodyGameObject")
                for _, f in ipairs(FINISHERS) do
                    local comp = body and body:call("getComponent(System.Type)", f[1])
                    if comp and pcall(comp.call, comp, f[2]) then
                        -- its own opening sets its data (and drops its items): ours to write isn't needed,
                        -- and the partner's drop flags would tell it the items are out already
                        gim.applying = false
                        gim.applied_at[id] = now()
                        gim.stats.finished = (gim.stats.finished or 0) + 1
                        return
                    end
                end
                break
            end
        end
    end
    for i = 0, count - 1 do
        local x = list:call("get_Item", i)
        local xt = x and x:get_type_definition():get_full_name()
        local w = xt and xt ~= "app.structure.GmDoorData" and want[xt]
        if w then
            local dirty = false
            local want_done = want[T_BASE_DATA] and want[T_BASE_DATA]._IsDone == true
            for fname, v in pairs(w) do
                local ok, cur = pcall(x.get_field, x, fname)
                local undo = protect and gim.no_undo[fname]
                if undo and ok then
                    local a, b = cur == true and 1 or tonumber(cur) or 0, v == true and 1 or tonumber(v) or 0
                    if (undo == "up" and b > a) or (undo == "down" and b < a) then
                        gim.stats.kept = (gim.stats.kept or 0) + 1
                        ok = false
                    end
                end
                if ok and is_door_ctx and (fname == "_IsOperable" or fname == "_IsInteractable")
                    and cur == true and v == false and not want_done then
                    ok = false
                end
                if ok and cur ~= v and not gim.unsaved[xt .. "." .. fname] then
                    x:set_field(fname, v)
                    dirty = true
                end
            end
            if dirty then
                pcall(x.call, x, "onDirty")
                changed = true
            end
        end
    end
    gim.applying = false
    local body = gc:call("get_BodyGameObject")
    if changed then
        gim.applied_at[id] = now()
        -- (mod70) half done here, and the partner's game has just finished it: the steps ours owed may run
        if gim.used[id] and now() - gim.used[id] > gim.HALF_WAIT and want[T_BASE_DATA] and want[T_BASE_DATA]._IsDone == true then
            ext.steps.replay_start()
        end
        gim.theirs[id], gim.back[id] = true, full == 2 or nil
        gim.stats.applied = gim.stats.applied + 1
        -- (mod66) a repair: no unlock trigger comes after it, and a running lock doesn't follow its data
        if opts.take and want[T_BASE_DATA] and want[T_BASE_DATA]._IsLock == false then
            pcall(function()
                local lk = body:call("getComponent(System.Type)", sdk.typeof("app.GmLockV2"))
                if lk and lk:get_field("_IsCurrLock") == true then lk:set_field("_IsCurrLock", false) end
            end)
        end
        local cur_go = body
        for _ = 1, 3 do
            if cur_go == nil then break end
            local dbl = cur_go:call("getComponent(System.Type)", gim.double_door_type)
            if dbl then
                pcall(dbl.call, dbl, "updateDoubleDoorState")
                break
            end
            local okp, par = pcall(function() return cur_go:call("get_Transform"):call("get_Parent") end)
            cur_go = okp and par and par:call("get_GameObject") or nil
        end
    end
    for _, cu in ipairs(gim.catch_up) do
        local v = want[cu[2]] and want[cu[2]][cu[3]]
        local comp = v and v ~= 0 and (cu[6] == nil or v >= cu[6]) and body and body:call("getComponent(System.Type)", cu[1])
        -- set up already, nobody busy with it here (if it has steps), and behind the data
        local okst, step = pcall(function() return comp and comp:get_field("_StepType") end)
        if comp and comp:call("get_IsAlreadySetup") == true and (not okst or step == nil or step == 0) then
            local behind
            if cu[4] == nil then behind = not gim.caught[id]
            elseif v == true then behind = comp:get_field(cu[4]) == false
            else behind = comp:get_field(cu[4]) ~= v end
            if behind then
                gim.caught[id] = true
                local ok
                if cu[5] == "assign" then
                    local m = comp:get_type_definition():get_method("app.IStructureDataUser.assignDataContainer(app.StructureDataContainer)")
                    ok = m ~= nil and pcall(m.call, m, comp, gc:call("get_SDC"))
                else
                    ok = pcall(comp.call, comp, cu[5])
                end
                if ok then gim.stats.caught = (gim.stats.caught or 0) + 1 end
            end
        end
    end
    local ok, entries, sig = pcall(gimmick_state, gc)
    if ok then gim.mark(id, entries, sig) end -- what we now have is not a change of ours
    if missing > 0 then return "absent", id, count end -- (mod66) the rest once it's loaded
    gim.absent[id] = nil -- an older one that waited
end

-- key-item triggers worth replaying: the outcome of using an item, never player input
local function key_outcome(name)
    return type(name) == "string" and (name:find("^UseKeyItem_Success") or name:find("^UseKeyItem_Use")) ~= nil
end

local TYPE_KEY_HOLDER = sdk.typeof("app.InteractTriggerKeyItemInventoryHolder")
local TYPE_LOCK = sdk.typeof("app.GmLockV2")
local TYPE_ITEM_SLOTS = sdk.typeof("app.GmMultipleUseKeyItem")
local TYPE_CORE = sdk.typeof("app.GimmickCore")
local M_TRIGGER_PROCESS = sdk.find_type_definition("app.InteractTrigger"):get_method("onProcessEvent(via.GameObject)")
local SIG_TRIGGER_PROCESS = "onProcessEvent(via.GameObject)"

-- A partner's own interaction with a gimmick that moves only itself (no scene, camera, inventory or
-- action of the player): replayed on our copy, so it switches, breaks and sounds here the game's way
-- instead of jumping to the partner's data. Checked in game: a light switch's InteractOn and a crate's
-- Broken change only the gimmick (its data, its debris) and leave our player alone. Never on anything
-- with a player action (a situation, an item used, a file, a lock, a door, a ladder, a puzzle of its
-- own class) or on the collectibles each player breaks for themselves. A drawer's Interact isn't
-- either: replayed, it changed its data but didn't open (the player's hand opens it).
gim.interaction = {
    -- trigger -> the part a gimmick must have for it
    names = { InteractOn = "app.GmStructureDataSwitcher", InteractOff = "app.GmStructureDataSwitcher", Broken = "app.GmDurabilityV2" },
    unsafe = {
        ["app.GmSituationInteractable"] = true, ["app.GmLockV2"] = true, ["app.GmDoorV3"] = true,
        ["app.GmDoubleDoorV3"] = true, ["app.GmSlideDoorV2"] = true, ["app.GmDoorCrash"] = true,
        ["app.GmItemBoxV2"] = true, ["app.GmTypewriterV3"] = true, ["app.GmFileV2"] = true,
        ["app.GmDetailSearch"] = true, ["app.GmUseKeyItemV3"] = true, ["app.GmLadderV2"] = true,
        ["app.GmJackActionV2"] = true, ["app.GmFragileSymbol"] = true, ["app.GmSafe"] = true,
        ["app.GmContainer"] = true, ["app.GmMultipleUseKeyItem"] = true, ["app.GmMultipleUseKeyItemTarget"] = true,
        ["app.GmWristTagAuthenticator"] = true, ["app.GmCRControl"] = true, ["app.GmTimer"] = true,
        ["app.GmBulldozerBreakObject"] = true, ["app.GmBulldozerBreakObjectController"] = true,
        ["app.GmStorageV2"] = true,
    },
}
-- the interaction triggers of a gimmick that may be replayed ({name = true}), or nil
gim.interaction_names = function(body)
    local parts, unsafe = {}, false
    local function scan(go)
        local okc, comps = pcall(function() return go:call("get_Components"):get_elements() end)
        for _, c in ipairs(okc and comps or {}) do
            local tn = c:get_type_definition():get_full_name()
            if tn:find("^app%.Gm") then
                parts[tn] = true
                -- a class of its own (Gm02_032, Gm99_108...): a puzzle with its own scene
                if gim.interaction.unsafe[tn] or tn:find("^app%.Gm%d") then unsafe = true end
            end
        end
    end
    scan(body)
    local ch = body:call("get_Transform"):call("get_Child")
    while ch and not unsafe do
        scan(ch:call("get_GameObject"))
        ch = ch:call("get_Next")
    end
    if unsafe then return nil end
    local want
    for name, part in pairs(gim.interaction.names) do
        if parts[part] then
            want = want or {}
            want[name] = true
        end
    end
    return want
end

-- the replayable triggers here, by address and by "context id|name"
local function trigger_index(t_now, force)
    local ti = gim.triggers
    if force then
        if t_now < ti.forced then return ti end -- not more than once in 2 s
        ti.forced = t_now + 2
    elseif ti.chapter == me.chapter and t_now < ti.t then
        return ti
    end
    -- (modified build) 5 s, was 30: an area streamed out meanwhile left triggers the game had freed in it
    ti.t, ti.chapter, ti.by_addr, ti.by_key = t_now + 5, me.chapter, {}, {}
    ti.names = ti.names or {} -- every name replayed so far (a miss on one of these rebuilds the index)
    -- the triggers on `go` (every holder on it) whose names pass `want`
    local function add(go, want, ctx_id, interaction)
        local core = go and not ctx_id and go:call("getComponent(System.Type)", TYPE_CORE)
        local ok, id = true, ctx_id
        if not ctx_id then ok, id = pcall(function() return core:call("get_ContextID"):call("ToString") end) end
        -- right after a load the gimmicks' IDs aren't assigned yet (all zeros): index them later
        if not ok or not id or id:find("^00000000%-0000") then return end
        local lock = go:call("getComponent(System.Type)", TYPE_LOCK)
        -- now and then get_Components hands back something that isn't an array
        local okc, comps = pcall(function() return go:call("get_Components"):get_elements() end)
        for _, c in ipairs(okc and comps or {}) do
            local okt, trs = pcall(function() return c:get_field("_Triggers"):get_elements() end)
            for _, t in ipairs(okt and trs or {}) do
                local name = t:get_field("_Name")
                if want(name) then
                    ti.by_addr[t:get_address()] = { id = id, name = name, interaction = interaction }
                    ti.by_key[id .. "|" .. name] = { trig = t, go = go, lock = lock, interaction = interaction }
                    ti.names[name] = true
                end
            end
        end
    end
    for _, h in ipairs(world.scene_components(TYPE_KEY_HOLDER)) do
        -- An item used is replayed only where it goes into item slots (the heart and lung). Anywhere
        -- else it starts the gimmick's own scene or puzzle (a key turned, the microscope's molecules,
        -- the pencil rubbing): replayed on the partner's side that takes the partner's camera and
        -- controls. Locks open on their own unlock triggers below; other outcomes come with the state.
        local go = h:call("get_GameObject")
        local okf, slots = pcall(function() return go:call("getComponent(System.Type)", TYPE_ITEM_SLOTS) ~= nil end)
        if okf and slots then add(go, key_outcome) end
    end
    for _, lock in ipairs(world.scene_components(TYPE_LOCK)) do
        local names = {}
        local okp, params = pcall(function() return lock:get_field("_UnlockParams"):get_elements() end)
        for _, prm in ipairs(okp and params or {}) do
            local n = prm:get_field("_TriggerName")
            if n and n ~= "" and n ~= "Interact" then names[n] = true end
        end
        if next(names) then add(lock:call("get_GameObject"), function(n) return names[n] == true end) end
    end
    -- interactions that move only the gimmick (its body and the parts right under it)
    for _, gc in ipairs(gimmick_contexts(t_now)) do
        local okb, body = pcall(gc.call, gc, "get_BodyGameObject")
        local okc, is_saw = pcall(function() return body and TYPE_GM99_086 and body:call("getComponent(System.Type)", TYPE_GM99_086) ~= nil end)
        local oki, want = pcall(function() return body and not (okc and is_saw) and gim.interaction_names(body) end)
        local id = okb and oki and want and context_id(gc)
        if id then
            local function is_wanted(n) return want[n] == true end
            add(body, is_wanted, id, true)
            local ch = body:call("get_Transform"):call("get_Child")
            while ch do
                add(ch:call("get_GameObject"), is_wanted, id, true)
                ch = ch:call("get_Next")
            end
        end
    end
    return ti
end

local function replayable(name)
    return key_outcome(name) or (gim.triggers.names or {})[name] == true
end
gim.trigger_index = trigger_index

sdk.hook(M_TRIGGER_PROCESS, function(args)
    -- (modified build) an interaction of our own next to our player (not a partner's replay): the input
    -- lock that may follow it is ours (a puzzle, an inspected item) and isn't undone by the lock watcher
    if not gim.trigger_applying and me.go ~= nil then
        pcall(function()
            local go = sdk.to_managed_object(args[3])
            local gp = go and go:call("get_Transform"):call("get_Position")
            local mp = me.go:call("get_Transform"):call("get_Position")
            if gp and mp and (gp - mp):length() < 4 then
                ext.own_interact_t = now()
                ext.dbg("we used %s", tostring(go:call("get_Name"))) -- (mod49)
            end
        end)
    end
    if gim.trigger_applying or not cfg.gimmick_sync or not world_shared() then return end
    local addr = sdk.to_int64(args[2])
    local t_now = now()
    local e = trigger_index(t_now).by_addr[addr]
    if e == nil then
        -- not indexed: rebuild only for names that look like an outcome
        local t = sdk.to_managed_object(args[2])
        local ok, name = pcall(function() return t:get_field("_Name") end)
        if not ok or not replayable(name) then return end
        e = trigger_index(t_now, true).by_addr[addr]
    end
    if e == nil then return end
    -- our game's own reaction to a replay (its chain fires more triggers) isn't news; one send per
    -- trigger is enough
    local key = e.id .. "|" .. e.name
    if t_now - (gim.applied_at[e.id] or -10) < 5 or t_now - (gim.trig_sent[key] or -10) < 10 then return end
    gim.trig_sent[key] = t_now
    -- an interaction carries the gimmick's state before it: the partner replays it only from the same
    -- state (where the result came first, the data has done it already)
    local before = ""
    if e.interaction then
        local ok, _, sig = pcall(gimmick_state, gim.by_id and gim.by_id[e.id])
        if not ok then return end
        before = sig
    end
    if #gim.out < 64 then
        gim.out[#gim.out + 1] = string.pack("<Bs1s1s1s2", MSG.GIMMICK_TRIGGER, me.chapter, e.id, e.name, before)
        gim.stats.live_sent = gim.stats.live_sent + 1
    end
end, nil)

-- a lock that is open already isn't opened again. Its own state says so (_IsCurrLock), not its data:
-- the partner's data (open, one more unlock) arrives before the trigger and the lock doesn't follow it
local function lock_open(lock)
    local ok, locked = pcall(lock.get_field, lock, "_IsCurrLock")
    return ok and locked == false
end

local function apply_trigger(data)
    local _, chapter, id, name, pos = string.unpack("<Bs1s1s1", data)
    if chapter ~= me.chapter then return end
    local before = #data >= pos + 1 and string.unpack("<s2", data, pos) or nil
    local key = id .. "|" .. name
    local t_now = now()
    local e = trigger_index(t_now).by_key[key] or trigger_index(t_now, true).by_key[key]
    if e == nil then return "missing" end -- not indexed (yet), or not loaded here
    if e.lock and lock_open(e.lock) then return end
    if e.interaction then
        local ok, _, sig = pcall(gimmick_state, gim.by_id and gim.by_id[id])
        if not ok or before == nil or before == "" or sig ~= before then
            gim.stats.interact_skipped = (gim.stats.interact_skipped or 0) + 1
            return
        end
    end
    -- the partner's data has counted this unlock already, and the lock counts it again when the trigger
    -- fires (on its next update): one off first, so it lands on the partner's count (a lock that wants
    -- two keys must not open on one)
    local d = e.lock and e.lock:get_field("_GmLockData")
    local count = d and d:get_field("_UnlockCount")
    local unlocks = false
    local okp, params = pcall(function() return e.lock:get_field("_UnlockParams"):get_elements() end)
    for _, prm in ipairs(okp and params or {}) do
        if prm:get_field("_TriggerName") == name then unlocks = true end
    end
    if unlocks then
        -- The partner's data for this lock, written just now, makes the lock drop the unlock: it waits
        -- until the lock has written its own state back (half a second), and the partner's data after
        -- it waits until the lock has opened.
        if t_now - (gim.applied_at[id] or -10) < 0.5 then return "wait" end
        if count and count > 0 then
            d:set_field("_UnlockCount", count - 1)
            pcall(d.call, d, "onDirty")
        end
        gim.hold[id] = t_now + 1.0
    end
    gim.trigger_applying = true
    pcall(e.trig.call, e.trig, SIG_TRIGGER_PROCESS, e.go)
    gim.trigger_applying = false
    gim.applied_at[id] = now()
    gim.stats.live_applied = gim.stats.live_applied + 1
    if e.interaction then gim.stats.interact_applied = (gim.stats.interact_applied or 0) + 1 end
end

-- the lobby owner sends every gimmick once to each partner who shows up in the same chapter
local function gimmick_full_sync(t_now, peer_id)
    gim.full_synced = gim.full_synced or {}
    gim.full_queues = gim.full_queues or {}
    if peer_id and not gim.full_synced[peer_id] then
        gim.full_synced[peer_id] = true
        local q = {}
        for _, gc in ipairs(gimmick_contexts(t_now)) do q[#q + 1] = gc end
        gim.full_queues[#gim.full_queues + 1] = { pid = peer_id, list = q }
        say("sending %d gimmick states to your partner", #q)
    end
    local job = gim.full_queues[1]
    if job == nil then return end
    for _ = 1, 20 do
        local gc = table.remove(job.list)
        if gc == nil then
            table.remove(gim.full_queues, 1)
            break
        end
        local id = context_id(gc)
        local ok, entries, sig = pcall(gimmick_state, gc)
        if id and ok and #entries > 0 then
            gim.mark(id, entries, sig)
            send_ctrl(pack_gimmick(id, entries, gim.back[id] and 2 or true), job.pid)
            gim.stats.sent = gim.stats.sent + 1
        end
    end
end

local function gimmick_flags()
    local gm = gimmick_manager()
    if gm == nil then return end
    local f1, f2 = gm:get_field("_GlobalBitFlags") or 0, gm:get_field("_GlobalBitFlags2") or 0
    if f1 ~= gim.flags_sent[1] or f2 ~= gim.flags_sent[2] then
        gim.flags_sent = { f1, f2 }
        send_ctrl(string.pack("<Bs1I4I4", MSG_GIMMICK_FLAGS, me.chapter, f1, f2))
    end
end

local function apply_gimmick_flags(data)
    local _, chapter, f1, f2 = string.unpack("<Bs1I4I4", data)
    local gm = gimmick_manager()
    if gm == nil or chapter ~= me.chapter then return end
    local c1, c2 = gm:get_field("_GlobalBitFlags") or 0, gm:get_field("_GlobalBitFlags2") or 0
    if c1 | f1 ~= c1 then pcall(gm.call, gm, "enableGlobalBitFlags", f1 & ~c1) end
    if c2 | f2 ~= c2 then pcall(gm.call, gm, "enableGlobalBitFlags2", f2 & ~c2) end
    gim.flags_sent = { gm:get_field("_GlobalBitFlags") or 0, gm:get_field("_GlobalBitFlags2") or 0 }
end

gimmick_ctrl = function(from, kind, data)
    if not world_shared() or not cfg.gimmick_sync or #gim.queue >= 2048 then return end
    local st_net = session.status
    gim.queue[#gim.queue + 1] = { kind = kind, data = data, guest = not (st_net and from == st_net.owner) }
end

-- the partner's gimmick messages, applied inside the game's GUI update
gim.state_of, gim.contexts_of, gim.id_of = gimmick_state, gimmick_contexts, context_id
-- (mod66) the sync check, in the host's game: what the partner has done and we haven't is taken here.
-- take: { { id, entries, their fingerprint }, ... }. Not one that went back on purpose, nor the same state
-- more than 4 times (a gimmick that keeps refusing it).
gim.take_theirs = function(take)
    local n = 0
    for _, e in ipairs(take) do
        local id, k = e[1], gim.took[e[1]]
        if k == nil or k.sig ~= e[3] then k = { sig = e[3], n = 0 } gim.took[id] = k end
        if k.n < 4 and not gim.back[id] and #gim.queue < 2048 then
            k.n = k.n + 1
            gim.queue[#gim.queue + 1] = { kind = MSG_GIMMICK, data = pack_gimmick(id, e[2], false), guest = true, take = true }
            ext.dbg("gimmick %s: done in the partner's game and not here: taken (%d)", id:sub(1, 8), k.n)
            n = n + 1
        end
    end
    return n
end
-- these gimmicks again, whole, to one partner (the sync check's repair)
gim.resend = function(pid, ids)
    local q = {}
    for _, id in ipairs(ids) do
        local gc = gim.by_id and gim.by_id[id]
        if gc then q[#q + 1] = gc end
    end
    if #q == 0 then return 0 end
    gim.full_queues = gim.full_queues or {}
    gim.full_queues[#gim.full_queues + 1] = { pid = pid, list = q }
    return #q
end

gim.absent, gim.absent_trig = {}, {}
-- (mod12) partner changes kept for gimmicks not loaded here: queued again once they are (every 2 s)
gim.recheck_absent = function()
    local t_now = now()
    if t_now < (gim.absent_t or 0) or not world_shared() then return end
    gim.absent_t = t_now + 2
    if next(gim.absent) == nil and next(gim.absent_trig) == nil then return end
    if ext.settled and not ext.settled() then return end
    gimmick_contexts(t_now)
    local delayed = {}
    -- (mod66) 200 at a time: most gimmicks of a chapter may be waiting for their area to load
    local id, m = gim.absent_at, nil
    if id ~= nil and gim.absent[id] == nil then id = nil end
    for _ = 1, 200 do
        id, m = next(gim.absent, id)
        if id == nil then break end
        local gc = gim.by_id[id]
        if gc then
            local okn, n = pcall(function() return gc:call("get_SDC"):get_field("_Structures"):call("get_Count") end)
            if m.have == nil or (okn and n ~= m.have) then
                gim.absent[id] = nil
                gim.queue[#gim.queue + 1] = m
            end
        end
    end
    gim.absent_at = id
    if next(gim.absent_trig) ~= nil then
        local idx = trigger_index(t_now)
        for key, m in pairs(gim.absent_trig) do
            if idx.by_key[key] then
                gim.absent_trig[key] = nil
                delayed[#delayed + 1] = m -- after the data: the lock's count is set first
            end
        end
    end
    for _, m in ipairs(delayed) do gim.queue[#gim.queue + 1] = m end
end

-- (mod19) one repair, once, in the host's own game: Chap3_02, where an item put in a slot (Gm02_027) never
-- played its scene (a partner's story step moved the flow during it) and three doors got locked again by
-- hand by mistake. The slot goes back to locked and the doors open; then a save and a load.
gim.REPAIRS = {} -- (mod24) the Chap3_02 repair ran once (2026-12-20); emptied so it never runs again
gim.repair_tick = function()
    local t = now()
    if t < (gim.repair_t or 0) or me.go == nil then return end
    gim.repair_t = t + 3
    if ext.settled and not ext.settled() then return end
    local st = session.status
    if st and not st.is_host then return end -- the host's world is the one saved
    local okd, s = pcall(fs.read, "re9coop_repairs_done.json")
    local okj, done = pcall(json.load_string, okd and s or "")
    done = (okj and type(done) == "table") and done or {}
    for _, r in ipairs(gim.REPAIRS) do
        if not done[r.id] and me.chapter == r.chapter then
            gimmick_contexts(t)
            local function find(short)
                for id, gc in pairs(gim.by_id or {}) do
                    if id:sub(1, #short) == short then return gc end
                end
            end
            local n = 0
            for _, short in ipairs(r.relock) do
                local gc = find(short)
                if gc then pcall(ext.relock_gimmick, gc) n = n + 1 end
            end
            for _, short in ipairs(r.open) do
                local gc = find(short)
                if gc then pcall(ext.unlock_gimmick, gc) n = n + 1 end
            end
            if n > 0 then
                done[r.id] = os.date("%Y-%m-%d %H:%M")
                pcall(fs.write, "re9coop_repairs_done.json", json.dump_string(done))
                say("REPAIR done (%d things): SAVE NOW, go back to the main menu, load that save, and put the item in the slot again", n)
            end
        end
    end
end

-- (mod70) Used, but never finished. A door one player opened moved the story on in both games (100 -> 200 -> 250)
-- and then stood still in both, used and not done: closed for good (the elevator door Gm21_003 in Chap4_1020,
-- 2026-12-26). Such a gimmick: used, not done, not locked, a story flow stepped around that moment and has stood
-- still for 25 s since. It's said and logged (host, once each); the menu's button marks it done.
gim.HALF_WAIT, gim.HALF_NEAR = 25, 12
gim.half_flow = function(used_t, t) -- a flow that stepped as it was used and stopped there
    for hash, a in pairs(ext.steps.at) do
        if (ext.steps.cur[hash] or 0) ~= 0 and a.t > used_t - 20 and a.t < used_t + 30 and t - a.t >= gim.HALF_WAIT then return hash end
    end
end
-- "door", "other", or nil (an ordinary door, which has its own sync); and its parts, for the log
gim.half_kind = function(body)
    local names, kind = {}, "other"
    local function scan(go)
        local okc, comps = pcall(function() return go:call("get_Components"):get_elements() end)
        for _, c in ipairs(okc and comps or {}) do
            local tn = c:get_type_definition():get_full_name()
            if tn:find("^app%.Gm") or tn:find("^app%.Gimmick") then
                names[#names + 1] = tn:sub(5)
                if tn == "app.GmDoorV3" or tn == "app.GmDoubleDoorV3" then kind = nil
                elseif kind and (tn:find("Door", 1, true) or tn:find("Elevator", 1, true)) then kind = "door" end
            end
        end
    end
    scan(body)
    local ch = body:call("get_Transform"):call("get_Child")
    for _ = 1, 40 do
        if ch == nil then break end
        scan(ch:call("get_GameObject"))
        ch = ch:call("get_Next")
    end
    return kind, table.concat(names, " ")
end
-- (mod72) Our own game (the host's) is opening it right now: used less than 60 s ago, not done, and our own game stepped
-- a story flow around then. The partner's game, with the same door done already in its world, went
-- 250 -> 300 at once and sent it: the door shut 9 s after it had opened here (Gm21_003, 2026-12-26). Its "done" and
-- its further steps on that flow wait those 60 s, and (mod73) for as long as any of us is within 8 m of it, 10
-- minutes at most: what we opened stays open until we're through. hash: that flow; id: that gimmick.
gim.OPENING, gim.OPENING_NEAR, gim.OPENING_MAX = 60, 8, 600
gim.anyone_near = function(id)
    local ok, near = pcall(function()
        local c = gim.by_id[id]:call("get_BodyGameObject"):call("get_Transform"):call("get_Position")
        if me.go and (me.go:call("get_Transform"):call("get_Position") - c):length() < gim.OPENING_NEAR then return true end
        for pid, p in pairs(peers) do
            local s = p.snaps and p.snaps[#p.snaps]
            if pid ~= LOOPBACK_ID and s and p.chapter == me.chapter and now() - (p.last or 0) < 5
                and (s.pos - c):length() < gim.OPENING_NEAR then return true end
        end
        return false
    end)
    return ok and near
end
gim.opening = function(id, hash)
    local st, t = session.status, now()
    if not (st and st.is_host) then return false end
    for gid, used_t in pairs(gim.used) do
        if (id == nil or gid == id) and t - used_t < gim.OPENING_MAX and (t - used_t < gim.OPENING or gim.anyone_near(gid)) then
            for h, at in pairs(ext.steps.own_t or {}) do
                if (hash == nil or h == hash) and at > used_t - 20 and at < used_t + 30 then return true end
            end
        end
    end
    return false
end
-- (mod71) for the log: a gimmick's parts, their plain fields and what they can do (only reads)
gim.dump = function(gc)
    local function plain(o)
        local t, td = {}, o:get_type_definition()
        for _ = 1, 4 do
            if td == nil or not td:get_full_name():find("^app%.") then break end
            for _, f in ipairs(td:get_fields()) do
                if not f:is_static() and #t < 60 then
                    local ok, v = pcall(o.get_field, o, f:get_name())
                    if ok and (type(v) == "number" or type(v) == "boolean" or type(v) == "string") then t[#t + 1] = f:get_name() .. "=" .. tostring(v) end
                end
            end
            td = td:get_parent_type()
        end
        return table.concat(t, " ")
    end
    pcall(function()
        local id = context_id(gc)
        ext.dbg("dump %s", tostring(id))
        local list = gc:call("get_SDC"):get_field("_Structures")
        for i = 0, (list and list:call("get_Count") or 0) - 1 do
            local x = list:call("get_Item", i)
            if x then ext.dbg("dump data %s: %s", x:get_type_definition():get_full_name(), plain(x)) end
        end
        local function scan(go)
            local okc, comps = pcall(function() return go:call("get_Components"):get_elements() end)
            for _, c in ipairs(okc and comps or {}) do
                local td = c:get_type_definition()
                local tn = td:get_full_name()
                if tn:find("^app%.") then
                    local m = {}
                    if tn:find("^app%.Gm") then
                        for _, x in ipairs(td:get_methods()) do if #m < 60 then m[#m + 1] = x:get_name() end end
                    end
                    ext.dbg("dump part %s on %s: %s | %s", tn, tostring(go:call("get_Name")), plain(c), table.concat(m, " "))
                end
            end
        end
        local body = gc:call("get_BodyGameObject")
        scan(body)
        local ch = body:call("get_Transform"):call("get_Child")
        for _ = 1, 20 do
            if ch == nil then break end
            scan(ch:call("get_GameObject"))
            ch = ch:call("get_Next")
        end
    end)
end
-- the half-done ones near us, nearest first. any: without the story's sign (the menu's button)
gim.half_list = function(t, any)
    local out = {}
    if me.go == nil then return out end
    local mp = me.go:call("get_Transform"):call("get_Position")
    gimmick_contexts(t)
    for id, used_t in pairs(gim.used) do
        local gc = gim.by_id[id]
        local flow = gim.half_flow(used_t, t)
        if gc and (any or (flow and t - used_t >= gim.HALF_WAIT)) then
            pcall(function()
                local body = gc:call("get_BodyGameObject")
                local d = (body:call("get_Transform"):call("get_Position") - mp):length()
                local bd = gc:call("get_SDC"):call("getStructureData(System.Type)", sdk.typeof(T_BASE_DATA))
                if d > (any and 5 or gim.HALF_NEAR) or bd:get_field("_IsDone") ~= false or bd:get_field("_IsLock") ~= false then return end
                local kind, parts = gim.half_kind(body)
                if kind then out[#out + 1] = { id = id, gc = gc, dist = d, kind = kind, parts = parts, flow = flow, name = body:call("get_Name") } end
            end)
        end
    end
    table.sort(out, function(a, b) return a.dist < b.dist end)
    return out
end
gim.half_tick = function()
    local t = now()
    if t < (gim.half_t or 0) then return end
    gim.half_t = t + 2
    local st = session.status
    if next(gim.used) == nil or me.go == nil or not world_shared() or not cfg.gimmick_sync or not (st and st.is_host) then return end
    if (ext.settled and not ext.settled()) or in_cutscene() or ext.player_busy() or ext.scene_chain() then return end
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and (p.flags or 0) & FLAG_CUTSCENE ~= 0 then return end
    end
    for id in pairs(gim.used) do -- (mod73) what it looks like open, once, in the log
        if gim.half_tried[id] == nil and gim.opening(id) then
            gim.half_tried[id] = false
            gim.dump(gim.by_id[id])
        end
    end
    for _, e in ipairs(gim.half_list(t)) do
        if not gim.half_tried[e.id] and not gim.opening(e.id) then
            gim.half_tried[e.id] = true
            ext.dbg("gimmick %s %s: used, never done, flow %d stands at %s (%s; %s)", e.id:sub(1, 8), tostring(e.name),
                e.flow, tostring(ext.steps.cur[e.flow]), e.kind, e.parts)
            -- (mod71) not finished by itself any more: marked done, Gm21_003 stayed shut, after a load too, and the
            -- game autosaved it that way (2026-12-26). What it's made of goes to the log instead.
            gim.dump(e.gc)
            say("something here was used and didn't finish. Don't save: if it stays shut, load the save from before it")
            return
        end
    end
end
gim.half_by_hand = function()
    local e = gim.half_list(now(), true)[1]
    if e == nil then say("nothing half done within 5 m: stand right at it") return end
    ext.dbg("gimmick %s %s: finished by hand (%s)", e.id:sub(1, 8), tostring(e.name), e.parts)
    ext.unlock_gimmick(e.gc)
end
ext.half_by_hand, ext.gim_dump = gim.half_by_hand, gim.dump

gim.gui_tick = function()
    pcall(gim.repair_tick)
    ext.try("half-done gimmick error", gim.half_tick) -- (mod70)
    pcall(gim.recheck_absent)
    if #gim.queue == 0 or not world_shared() then return end
    if ext.settled and not ext.settled() then return end -- (see the story's wait)
    -- (modified build) the partner's gimmick changes wait while our player is in an interaction: written
    -- into a puzzle we were solving (both at the atoms), it ended under us and left our player frozen with
    -- its controls on screen. They're applied as soon as we're out (2 minutes at most).
    if ext.player_busy and ext.player_busy() and now() - (ext.own_interact_t or -100) < 180 then
        gim.busy_since = gim.busy_since or now()
        if now() - gim.busy_since < 120 then return end
    else
        gim.busy_since = nil
    end
    local queue = gim.queue
    gim.queue = {}
    for i, m in ipairs(queue) do
        if i > 40 then -- the rest next frame (a full sync is ~500 messages)
            for j = i, #queue do gim.queue[#gim.queue + 1] = queue[j] end
            break
        end
        local ok, err
        if m.kind == MSG_GIMMICK then
            local id, have
            ok, err, id, have = pcall(apply_gimmick, m.data, m.guest, m)
            if ok and err == "held" then gim.queue[#gim.queue + 1] = m end
            if ok and err == "absent" and id then m.have, m.late, gim.absent[id] = have, true, m end -- the latest one wins
        elseif m.kind == MSG_GIMMICK_FLAGS then
            ok, err = pcall(apply_gimmick_flags, m.data)
        elseif m.kind == MSG.GIMMICK_TRIGGER then
            ok, err = pcall(apply_trigger, m.data)
            -- the gimmick may not be indexed yet: try again for 10 s (if it isn't loaded here at all,
            -- its data follows with the state sync)
            if ok and (err == "missing" or err == "wait") then
                m.till = m.till or now() + 10
                if now() < m.till then
                    gim.queue[#gim.queue + 1] = m
                elseif err == "missing" then
                    -- (mod12) not loaded here: kept until its area loads (an unlock the partner did far away)
                    local okk, _, _, cid, name = pcall(string.unpack, "<Bs1s1s1", m.data)
                    if okk and cid then
                        m.till = nil
                        gim.absent_trig[cid .. "|" .. name] = m
                    end
                end
            end
        end
        if ok == false then ext.fault("gimmick error", err) end
    end
end

gimmick_reset = function()
    -- (mod68) the same world, our player only read again (another folder, a view switch): what the partner did and
    -- waits here was thrown away
    local keep = me.redetect_same and not ext.unloading
        and { "queue", "absent", "absent_trig", "sig", "shape", "prog", "back", "theirs", "took", "applied_at", "out", "used", "half_tried" } or {}
    for i, k in ipairs(keep) do keep[i] = { k, gim[k] } end
    gim.sig, gim.sent_at, gim.applied_at, gim.contexts, gim.cursor, gim.out, gim.hold = {}, {}, {}, nil, 1, {}, {}
    gim.caught = {}
    gim.shape, gim.prog, gim.back, gim.theirs, gim.took, gim.moved_t, gim.absent_at = {}, {}, {}, {}, {}, nil, nil
    gim.absent, gim.absent_trig, gim.absent_t = {}, {}, nil
    gim.used, gim.half_tried = {}, {}
    gim.queue, gim.triggers, gim.trig_sent = {}, { by_addr = {}, by_key = {}, t = 0, chapter = "", forced = 0 }, {}
    gim.ids, gim.by_id = {}, {}
    gim.full_pending, gim.full_done_for, gim.full_synced, gim.full_queues, gim.flags_sent = nil, nil, {}, {}, { -1, -1 }
    for _, e in ipairs(keep) do gim[e[1]] = e[2] end
end

gimmicks_late = function(t_now)
    -- (modified build) not in the first moments after a load: the gimmicks are still being set up there
    -- (context IDs all zeros) and store() on a half-made one reads nulls
    if ext.settled and not ext.settled() then return end
    if not world_shared() or not cfg.gimmick_sync then return end
    gimmick_scan(t_now)
    local st_net = session.status
    gim.full_synced = gim.full_synced or {}
    local queued_one = false
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and p.chapter == me.chapter and #p.snaps > 0
            and not gim.full_synced[pid] and ext.may_full_sync(st_net, pid) then
            gimmick_full_sync(t_now, pid)
            queued_one = true
        end
    end
    if not queued_one then gimmick_full_sync(t_now, nil) end
    if #gim.out > 0 then
        local out = gim.out
        gim.out = {}
        for _, blob in ipairs(out) do send_ctrl(blob) end
        gim.stats.sent = gim.stats.sent + #out
    end
    if t_now >= (gim.next_flags or 0) then
        gim.next_flags = t_now + 1
        gimmick_flags()
    end
end
end
-- Drawers, cabinet doors, levers: moved with the player's hand. A gimmick of this kind keeps, for each
-- of its positions, the joints it moves and where to (GmStorageV2 / GmSwitchV2 _Params: GimmickParam
-- with GimmickInterpolationParam entries: _JointName "Drawer", the target _Position / _Rotation); the
-- player's action takes the joint there (InteractActionPlayerAction, its _TargetJointName the same).
-- The partner's game got only the gimmick's data, which moves nothing (its index, its action type,
-- its interpolation timer written: the drawer stayed shut). So the game whose player moves such a
-- joint sends its local position and rotation 15 times a second while it moves, and once more when
-- it stops; the partner's game takes its copy's joint there (written every frame, eased) and holds it
-- 5 s more: a drawer near a player is put back to its data's pose by its own update every frame while
-- its data says closed (GmStorageData._ActionType 0), and stays wherever its joint is once the data
-- says opened (2), which comes with the gimmick states. Only gimmicks within 8 m of a player are watched.
;(function()
local NEAR, HZ = 8, 15
local J = { index = {}, index_t = 0, index_chapter = "", near = {}, near_t = 0, last = {}, moving = {}, drive = {},
    driven_at = {}, next = 0, late_t = nil, stats = { sent = 0, applied = 0 } }
ext.gim_joints = J

-- the moving joints of the gimmicks within 16 m of a player: id -> { body, joints, storage }; looked
-- at every 2 s (a gimmick's area loads when a player comes near), each body's parts read once
local function joints_of(body)
    local joints, storage = {}, nil
    local okc, comps = pcall(function() return body:call("get_Components"):get_elements() end)
    for _, c in ipairs(okc and comps or {}) do
        local tn = c:get_type_definition():get_full_name()
        if tn == "app.GmStorageV2" then storage = c end
        if tn == "app.GmStorageV2" or tn == "app.GmSwitchV2" then
            local okp, params = pcall(function() return c:get_field("_Params"):get_elements() end)
            for _, prm in ipairs(okp and params or {}) do
                local oki, inner = pcall(function() return prm:get_field("_Params"):get_elements() end)
                for _, q in ipairs(oki and inner or {}) do
                    local okj, j = pcall(q.get_field, q, "_Joint")
                    if okj and j then
                        local a = j:get_address()
                        local dup = false
                        for _, x in ipairs(joints) do if x:get_address() == a then dup = true end end
                        if not dup then joints[#joints + 1] = j end
                    end
                end
            end
        end
    end
    return #joints > 0 and { joints = joints, storage = storage } or false
end

local function build_index(t_now, force)
    if not force and t_now < J.index_t and J.index_chapter == me.chapter then return end
    J.index_t = t_now + 2
    if J.index_chapter ~= me.chapter then J.cache, J.index_chapter = {}, me.chapter end
    J.cache = J.cache or {}
    local here = me.go and me.go:call("get_Transform"):call("get_Position")
    local there = peer_position and peer_position()
    if here == nil then return end
    local idx = {}
    for _, gc in ipairs(gim.contexts_of(t_now)) do
        local okb, body = pcall(gc.call, gc, "get_BodyGameObject")
        if okb and body then
            local okp, p = pcall(function() return body:call("get_Transform"):call("get_Position") end)
            if okp and ((p - here):length() < NEAR * 2 or (there and (p - there):length() < NEAR * 2)) then
                local a = body:get_address()
                local c = J.cache[a]
                if c == nil then
                    c = joints_of(body)
                    J.cache[a] = c
                end
                local id = c and gim.id_of(gc)
                if id then idx[id] = { body = body, joints = c.joints, storage = c.storage } end
            end
        end
    end
    J.index = idx
end

-- the ones near a player (every second)
local function near_list(t_now)
    if t_now < J.near_t then return J.near end
    J.near_t = t_now + 1
    local here = me.go:call("get_Transform"):call("get_Position")
    local there = peer_position and peer_position()
    local list = {}
    for id, g in pairs(J.index) do
        local ok, p = pcall(function() return g.body:call("get_Transform"):call("get_Position") end)
        if ok and ((p - here):length() < NEAR or (there and (p - there):length() < NEAR)) then list[#list + 1] = id end
    end
    J.near = list
    return list
end

local function moved(a, b)
    return math.abs(a[1] - b[1]) + math.abs(a[2] - b[2]) + math.abs(a[3] - b[3]) > 0.002
        or math.abs(a[4] - b[4]) + math.abs(a[5] - b[5]) + math.abs(a[6] - b[6]) + math.abs(a[7] - b[7]) > 0.002
end

ext.joint_scan = function(t_now)
    if me.go == nil or t_now < J.next then return end
    J.next = t_now + 1 / HZ
    build_index(t_now)
    for _, id in ipairs(near_list(t_now)) do
        local g = J.index[id]
        -- a drawer's open / closed state (GmStorageData._ActionType) isn't in the gimmick's stored state
        -- (store() leaves GmStorageData out): it goes with the joint, or the partner's copy is shut
        -- again by its own update once the hold ends
        local okd, act = pcall(function() return g.storage and g.storage:get_field("_GmStorageData"):get_field("_ActionType") end)
        act = okd and type(act) == "number" and act or 255
        for k, j in ipairs(g and g.joints or {}) do
            local key = id .. ":" .. k
            local ok, lp, lr = pcall(function() return j:call("get_LocalPosition"), j:call("get_LocalRotation") end)
            if ok and lp and lr then
                local v = { lp.x, lp.y, lp.z, lr.x, lr.y, lr.z, lr.w }
                local last = J.last[key]
                J.last[key] = v
                local ours = J.drive[key] == nil and t_now - (J.driven_at[key] or -10) > 0.5
                if ours and last and moved(v, last) then
                    J.moving[key] = t_now
                    world.out[#world.out + 1] = string.pack("<Bs1s1Bfffffff BB", MSG.GIM_JOINT, me.chapter, id, k, v[1], v[2], v[3], v[4], v[5], v[6], v[7], 0, act)
                    J.stats.sent = J.stats.sent + 1
                elseif ours and J.moving[key] and t_now - J.moving[key] > 0.3 then
                    J.moving[key] = nil
                    world.out[#world.out + 1] = string.pack("<Bs1s1Bfffffff BB", MSG.GIM_JOINT, me.chapter, id, k, v[1], v[2], v[3], v[4], v[5], v[6], v[7], 1, act)
                end
            end
        end
    end
end

ext.joint_ctrl = function(data)
    local _, chapter, id, k, x, y, z, qx, qy, qz, qw, final, act = string.unpack("<Bs1s1Bfffffff BB", data)
    if chapter ~= me.chapter then return end
    build_index(now())
    if J.index[id] == nil and now() - (J.forced_t or -10) > 1 then
        J.forced_t = now()
        build_index(now(), true)
    end
    local g = J.index[id]
    local j = g and g.joints[k]
    if j == nil then return end
    if g.storage and act ~= 255 then
        pcall(function() g.storage:get_field("_GmStorageData"):set_field("_ActionType", act) end)
    end
    J.drive[id .. ":" .. k] = { j = j, pos = Vector3f.new(x, y, z), rot = Quaternion.new(qw, qx, qy, qz), t = now(), final = final == 1 }
    J.stats.applied = J.stats.applied + 1
end

-- every frame: our copies' joints eased toward the partner's
re.on_application_entry("LateUpdateBehavior", function()
    if next(J.drive) == nil then return end
    if me.go == nil then J.drive = {} return end -- (modified build) a load screen: those joints are going away
    local t = now()
    local dt = math.min(0.1, t - (J.late_t or t))
    J.late_t = t
    local f = math.min(1, math.max(dt, 1 / 120) * HZ)
    for key, dv in pairs(J.drive) do
        local ok = pcall(function()
            local lp, lr = dv.j:call("get_LocalPosition"), dv.j:call("get_LocalRotation")
            local np = lp + (dv.pos - lp) * f
            local nr = lr:slerp(dv.rot, f)
            dv.j:call("set_LocalPosition", np)
            dv.j:call("set_LocalRotation", nr)
            J.driven_at[key] = t
            J.last[key] = { np.x, np.y, np.z, nr.x, nr.y, nr.z, nr.w }
            -- held 5 s after the last: a drawer whose data still says closed is put back shut by its own
            -- update every frame (near a player), until the partner's data ("opened") arrives; then it
            -- stays where the joint is
            if t - dv.t > (dv.final and 5 or 3) then
                dv.j:call("set_LocalPosition", dv.pos)
                dv.j:call("set_LocalRotation", dv.rot)
                J.drive[key] = nil
            end
        end)
        if not ok then J.drive[key] = nil end
    end
end)
end)()


-------------------------------------------------------------------------------------------------
-- shared story progress and chapters
-------------------------------------------------------------------------------------------------
-- The chapter's level flows (app.LevelFlowManager, ~640 per chapter) each keep a progress number
-- (_ProgressiveNumberList: flow hash -> step). Every step either game takes
-- (LevelFlowManager.setProgressiveNumber) is sent to the partner, whose game takes the same step
-- through requestChangeProgressiveNumber, the game's own way to move a flow on. On joining, the lobby
-- owner sends every flow that has moved. Chapters: when the lobby owner is in another chapter, the
-- guest's game jumps there (MainGameFlowManager.setOverrideNextJumpScene + requestGameJump) after
-- a 5 s countdown, unless "Follow the host to new chapters" is off.
local story, story_late
do
local M_SET_PROGRESS = sdk.find_type_definition("app.LevelFlowManager"):get_method("setProgressiveNumber(System.UInt32, System.Int32)")
local T_MEDIATOR = "app.TimelineEventMediator"

story = {
    expect = {},          -- flow hash -> value we asked for (its echo isn't sent back)
    redo = {}, redo_t = 0, -- (mod53) flow hash -> our step to say again
    own_at = {}, own_val = {}, -- flow hash -> when our own game last stepped it, and to what
    out = {},
    wait = {},            -- the partner's steps that came while our game was still setting up
    full_done_for = nil,
    follow = { target = nil, at = 0, tries = 0 },
    stats = { sent = 0, applied = 0, jumps = 0 },
}

local function level_flow()
    return sdk.get_managed_singleton("app.LevelFlowManager")
end

-- true while a cutscene plays here (cached per frame)
local cutscene_cache = { t = -1, v = false }
in_cutscene = function()
    local t = now()
    if t ~= cutscene_cache.t then
        cutscene_cache.t = t
        local m = sdk.get_managed_singleton(T_MEDIATOR)
        local ok, v = pcall(function() return m and m:call("get_IsPlayingCutScene") end)
        cutscene_cache.v = ok and v == true
        if cutscene_cache.v then ext.cut_last, ext.cut_played = t, t end
    end
    return cutscene_cache.v
end

local progress_list
story.flows = function() return progress_list() end
progress_list = function()
    local lf = level_flow()
    local d = lf and lf:get_field("_ProgressiveNumberList")
    local entries = d and d:get_field("_entries")
    local n = d and d:get_field("_count") or 0
    local out = {}
    if entries then
        for i, e in ipairs(elements(entries) or {}) do
            if i > n then break end
            local h = e:get_field("hashCode")
            if h and h >= 0 then out[e:get_field("key")] = e:get_field("value") end
        end
    end
    return out
end

-- (mod54) The partner's steps one at a time. They were all asked for in the same frame, and the game keeps
-- only the last request per flow: 100, 200, 300 became 300, and what the skipped steps do (start another flow,
-- a scene, move the mission on) never ran here. Chap3_05, 2026-12-22: flow 2327839507 went 300 -> 500, its
-- 400 moves the mission's flow on from 1000, and the mission stood still for good.
-- q: flow hash -> { list = values to come, asked, t }. After each step our own game gets time to go on by
-- itself (1 s for the host, whose game runs the story; 0.15 s for a guest); a step it has passed is dropped.
-- paths: chapter -> flow -> step -> { to, auto, req }: how our game went on by itself, kept in a file. It fills
-- in steps missing from a jump, and moves a flow on that stands still although all it had last time is there.
local steps = { own = {}, q = {}, cur = {}, at = {}, trace = {}, healed = {}, last_t = 0, cur_t = 0, FILE = "re9coop_story_paths.json" }
story.steps = steps
ext.steps = steps
-- (mod70) A half-done gimmick has just been finished: our game now takes the steps it owed (200, 250), after the last
-- one (300). They were held back as late, each turned into 300, and what they do (the door's opening) never ran.
-- For 5 s they go through, here only (not sent); then each flow goes back to the furthest it had been.
steps.replay_start = function() steps.replay = { till = now() + 5, top = {} } end
steps.replay_step = function(hash, stay)
    local r = steps.replay
    if r == nil or now() >= r.till then return false end
    r.top[hash] = math.max(r.top[hash] or stay, stay)
    return true
end
steps.replay_end = function(lf)
    local r = steps.replay
    if r == nil or now() < r.till then return end
    steps.replay = nil
    for hash, top in pairs(r.top) do
        local ok, cur = pcall(lf.call, lf, "getProgressiveNumber", hash)
        if ok and type(cur) == "number" and cur < top then
            ext.dbg("story: flow %d back on from %d to %d", hash, cur, top)
            steps.push(hash, top)
        end
    end
end
steps.load = function()
    if steps.paths == nil then
        local ok, d = pcall(function() return json.load_string(fs.read(steps.FILE)) end)
        steps.paths = ok and type(d) == "table" and d or {}
    end
    return steps.paths
end
steps.reset = function()
    steps.q, steps.cur, steps.at, steps.trace, steps.healed, steps.seen = {}, {}, {}, {}, {}, nil
    steps.last_t, steps.cur_t, steps.passed, steps.own = now(), 0, {}, {}
    steps.replay, steps.own_t, steps.held = nil, {}, {}
end
-- (mod55) Our game takes, later, a step the partner's had taken and that was applied here: the flow had gone on,
-- and it went back (2000 -> 1550, a frame after each step applied), was pushed on again, and so round and round,
-- scenes and boss with it (Chap3_05, 2026-12-22). Such a step is swallowed, once each: later on, the same value
-- is a real change (a puzzle turned back). Returns where the flow stays, or nil.
steps.late = function(hash, value)
    local p, cur = steps.passed and steps.passed[hash], steps.cur[hash]
    -- (mod62) also the steps in between, which the partner's game jumped over or never sent: 1000 (theirs) -> 850
    -- (ours, late) took the flow back in both games, in the middle of the boss (Chap4_1020, 2026-12-23). Past our
    -- own game's last step and short of where the partner's took the flow: late.
    local own = steps.own[hash]
    if own and cur and own < value and value < cur then
        steps.own[hash] = value
        if p then p[value] = nil end
        return cur
    end
    if p == nil or not p[value] then return nil end
    p[value] = nil
    return cur and cur > value and cur or nil
end
steps.edge = function(hash, value)
    local f = (steps.load()[me.chapter] or {})[tostring(hash)]
    return f and f[tostring(value)] or nil
end
-- a step is being taken here; natural: by our own game
steps.note = function(hash, value, natural)
    local t = now()
    local a, at = steps.cur[hash], steps.at[hash]
    if natural and a and a ~= 0 and value > a and not steps.no_learn then
        -- what else moved since the flow came to `a`; auto: it went on at once after something else did
        local req, auto
        if at then
            req, auto = {}, at.natural and t - at.t < 0.1
            for i = #steps.trace, 1, -1 do
                local e = steps.trace[i]
                if e.t < at.t then break end
                if e.h ~= hash then
                    local k = tostring(e.h)
                    if req[k] == nil then req[k] = e.v end
                    if t - e.t < 0.1 then auto = true end
                end
            end
        end
        local all = steps.load()
        local ch = all[me.chapter] or {}
        all[me.chapter] = ch
        local f = ch[tostring(hash)] or {}
        ch[tostring(hash)] = f
        local old = f[tostring(a)]
        if old == nil or value < old.to then
            f[tostring(a)] = { to = value, auto = auto == true, req = req or {} }
            steps.dirty = true
        elseif value == old.to and at then
            -- seen again: only what was there both times counts
            old.req = old.req or {} -- (mod55) (an empty one isn't kept in the file)
            for k, v in pairs(old.req) do
                local w = req[k] or steps.cur[tonumber(k)] or 0
                if w < v then old.req[k] = w > 0 and w or nil steps.dirty = true end
            end
        end
    end
    ext.step_t = t -- (mod62) see foes.story_away
    if natural then -- (mod72) see gim.opening
        steps.own_t = steps.own_t or {}
        steps.own_t[hash] = t
    end
    -- (mod62) how far our own game has come by itself: from its own steps, or where the flow stood when the
    -- partner's first step came (or took it back)
    if natural or (a and value < a) then steps.own[hash] = value
    elseif steps.own[hash] == nil then steps.own[hash] = a or 0 end
    if not natural then
        steps.passed = steps.passed or {}
        steps.passed[hash] = steps.passed[hash] or {}
        if a and value < a then steps.passed[hash] = {} else steps.passed[hash][value] = true end
    end
    steps.cur[hash], steps.at[hash] = value, { t = t, natural = natural }
    steps.trace[#steps.trace + 1] = { t = t, h = hash, v = value }
    if #steps.trace > 3000 then table.move(steps.trace, 1001, #steps.trace + 1000, 1) end
    steps.last_t = t
end
steps.push = function(hash, value, back)
    value = math.tointeger(value) or value -- (from the file it may come as 100.0)
    local e = steps.q[hash]
    if back or e == nil then
        e = { list = {}, t = -100 }
        steps.q[hash] = e
    end
    e.back = back or nil
    local last = e.list[#e.list]
    if last and value <= last then
        if value == last then return end
        for i, v in ipairs(e.list) do
            if value == v then return end
            if value < v then table.insert(e.list, i, value) return end
        end
    end
    e.list[#e.list + 1] = value
end
-- in the game's GUI update
steps.pump = function(lf)
    local st = session.status
    local gap = st and st.is_host and 1.0 or 0.15
    for hash, e in pairs(steps.q) do
        local t = now()
        local ok, cur = pcall(lf.call, lf, "getProgressiveNumber", hash)
        cur = ok and type(cur) == "number" and cur or 0
        while e.list[1] and not e.back and e.list[1] <= cur do table.remove(e.list, 1) end
        if e.back and e.list[1] == cur then table.remove(e.list, 1) e.back = nil end
        if #e.list == 0 then
            steps.q[hash] = nil
        elseif e.asked and cur < e.asked and not e.back and t - e.t < 2 then
            -- the game hasn't taken it yet
        elseif t - e.t >= gap then
            if ext.scene_starting() then return end -- (mod45) the rest after the scene
            local v = e.list[1]
            if not e.back and cur ~= 0 then
                local p = steps.edge(hash, cur)
                if p and p.to > cur and p.to < v then v = math.tointeger(p.to) or v end
            end
            e.asked, e.t, e.n = v, t, v == e.asked and (e.n or 1) + 1 or 1
            if e.n > 5 then -- the game won't have it
                steps.q[hash] = nil
            else
                story.expect[hash] = { v = v, t = t }
                pcall(lf.call, lf, "requestChangeProgressiveNumber", hash, v)
                story.stats.applied = story.stats.applied + 1
            end
        end
    end
end
steps.met = function(p)
    local n = 0
    for k, v in pairs(p.req or {}) do if (steps.cur[tonumber(k)] or 0) < v then n = n + 1 end end
    return n == 0, n
end
-- the host: nothing has moved for 20 s and a flow stands where, with all that's here now, it went on at once
-- the last time: it's moved on (each step once)
steps.heal = function(t)
    if t - steps.last_t < 20 or t - (me.loaded_at or 0) < 30 or next(steps.q) or #story.wait > 0 then return end
    for h, f in pairs(steps.load()[me.chapter] or {}) do
        local hash = tonumber(h)
        local a = steps.cur[hash]
        local p = a and a ~= 0 and f[tostring(a)]
        local key = h .. ":" .. tostring(a)
        if p and p.auto and not steps.healed[key] and steps.met(p) then
            steps.healed[key] = true
            steps.last_t = t - 15 -- the next one 5 s later
            ext.dbg("story: flow %s stood still at %d with everything there: moved on to %d", h, a, p.to)
            say("the mission had stopped here: moved it on (%d -> %d)", a, p.to)
            steps.push(hash, p.to)
            return
        end
    end
end
-- the menu's button: the chapter's main flow (the one with the most known steps) goes on one step
steps.force = function()
    local best, bn, bp
    for h, f in pairs(steps.load()[me.chapter] or {}) do
        local n = 0
        for _ in pairs(f) do n = n + 1 end
        local hash = tonumber(h)
        local p = f[tostring(steps.cur[hash] or 0)]
        if p and n > (bn or 5) then best, bn, bp = hash, n, p end
    end
    if best == nil then say("I don't know the mission's next step here (nobody has played past it with this mod yet)") return end
    say("mission moved on by hand: %d -> %d", steps.cur[best], bp.to)
    ext.dbg("story: flow %d moved on by hand %d -> %d", best, steps.cur[best], bp.to)
    steps.push(best, bp.to)
end
-- every 5 s the host says where all its flows are. One where the guest is behind twice in a row is caught up
-- (a step the guest's own game had set back, or that got lost, left it behind until a check came through).
steps.tick = function(t)
    local lf = level_flow()
    if lf == nil or me.go == nil then return end
    local st = session.status
    if t >= steps.cur_t then
        steps.cur_t = t + 5
        for h, v in pairs(story.flows()) do steps.cur[h] = v end
        if st and st.is_host and ext.settled and ext.settled() then
            for pid, p in pairs(peers) do
                if pid ~= LOOPBACK_ID and p.chapter == me.chapter and #p.snaps > 0 and not (ext.old_world and ext.old_world(pid)) then
                    if steps.flat == nil or steps.flat_t ~= t then
                        local out, n = {}, 0
                        for h, v in pairs(steps.cur) do
                            if v ~= 0 and n < 3000 then n = n + 1 out[n] = string.pack("<I4i4", h, v) end
                        end
                        steps.flat, steps.flat_t = string.pack("<Bs1I2", MSG.FLOWS, me.chapter, n) .. table.concat(out), t
                    end
                    send_ctrl(steps.flat, pid)
                end
            end
        end
    end
    if steps.dirty and t >= (steps.save_t or 0) then
        steps.dirty, steps.save_t = nil, t + 30
        pcall(fs.write, steps.FILE, json.dump_string(steps.load()))
    end
    steps.replay_end(lf) -- (mod70)
    for hash, h in pairs(steps.held or {}) do -- (mod72)
        if not gim.opening(nil, hash) then
            steps.held[hash] = nil
            if h.v > (steps.cur[hash] or 0) then
                ext.dbg("story: flow %d: the partner's %d, held while ours opened, goes on", hash, h.v)
                steps.push(hash, h.v)
            end
        end
    end
    if (ext.settled and not ext.settled()) or ext.story_hold() or ext.scene_starting() then return end
    if st and st.is_host and not ext.player_busy() and t >= (steps.heal_t or 0) then
        steps.heal_t = t + 1
        steps.heal(t)
    end
    if next(steps.q) and not steps.pumping then
        steps.pumping = true
        ext.later(function() steps.pumping = nil steps.pump(lf) end)
    elseif steps.pumping and t - (steps.pump_t or t) > 2 then
        steps.pumping = nil -- the job was dropped (a load)
    end
    steps.pump_t = steps.pumping and (steps.pump_t or t) or nil
end
ext.flows_ctrl = function(from, data)
    local st = session.status
    if not world_shared() or not cfg.story_sync or not st or st.is_host or from ~= st.owner then return end
    local _, chapter, n, pos = string.unpack("<Bs1I2", data)
    if chapter ~= me.chapter then steps.seen = nil return end
    local mine, seen, behind = story.flows(), steps.seen or {}, {}
    local calm = (ext.settled == nil or ext.settled()) and not ext.story_hold()
    for _ = 1, n do
        local h, v
        h, v, pos = string.unpack("<I4i4", data, pos)
        if v > (mine[h] or 0) then
            behind[h] = v
            if calm and seen[h] and steps.q[h] == nil then steps.push(h, v) end
        end
    end
    steps.seen = behind
end
ext.story_force = function() ext.later(steps.force) end

sdk.hook(M_SET_PROGRESS, function(args)
    -- (mod49) every story step in the log, alone too: what the game did before and after a scene that froze us
    if me.go and now() - (me.loaded_at or 0) > 5 then
        pcall(function()
            local h, v = sdk.to_int64(args[3]) & 0xFFFFFFFF, int32(sdk.to_int64(args[4]))
            local x = story.expect[h]
            ext.dbg("story step: flow %d -> %d%s", h, v, x and x.v == v and " (partner's)" or "")
        end)
    end
    local hash = sdk.to_int64(args[3]) & 0xFFFFFFFF
    local value = int32(sdk.to_int64(args[4]))
    local ex = story.expect[hash]
    if me.go and me.chapter ~= "" and cfg.story_sync and not (ex and ex.v == value) then -- (mod55)
        local okl, stay = pcall(steps.late, hash, value)
        if okl and stay and steps.replay_step(hash, stay) then -- (mod70)
            ext.dbg("story: flow %d takes the %d it owed (it was at %d)", hash, value, stay)
            return
        end
        if okl and stay then
            args[4] = sdk.to_ptr(stay)
            ext.dbg("story: flow %d stays at %d (our game's late %d, the partner had done it)", hash, stay, value)
            return
        end
    end
    if me.go and me.chapter ~= "" then
        pcall(steps.note, hash, value, not (ex and ex.v == value and now() - ex.t < 5))
    end
    if not world_shared() or not cfg.story_sync then return end
    if ex then story.expect[hash] = nil end
    if ex and ex.v == value and now() - ex.t < 5 then return end -- (mod53) 5 s: an old mark hid our own step
    story.own_at[hash], story.own_val[hash] = now(), value
    -- (mod53) a guest says each step of its own again after 4 and 15 s (a repeat changes nothing): one that got
    -- lost left the host's mission waiting up to 100 s, or for good
    local st_o = session.status
    if st_o and not st_o.is_host then story.redo[hash] = { v = value, t = now() + 4, n = 1 } end
    if #story.out < 128 then
        story.out[#story.out + 1] = string.pack("<Bs1I4i4", MSG_STORY, me.chapter, hash, value)
    end
end, nil)

local function apply_story(data, from)
    local kind, chapter, hash, value = string.unpack("<Bs1I4i4", data)
    if chapter ~= me.chapter then return end
    local lf = level_flow()
    if lf == nil then return end
    local ok, cur = pcall(lf.call, lf, "getProgressiveNumber", hash)
    if ok and cur == value then return end
    -- a whole-chapter catch-up only moves flows on, never back; and so do the guest's steps: a guest whose
    -- world was behind (a new game in the chapter) sent its earlier steps, the host's flows went back and
    -- the game locked again the doors those steps lock (found in a host's save after a session)
    local st_net = session.status
    local from_owner = st_net and from ~= nil and from == st_net.owner
    if (kind == MSG.STORY_FWD or not from_owner) and ok and type(cur) == "number" and cur > value then
        story.stats.back = (story.stats.back or 0) + 1
        return
    end
    -- Two games stepping the same flow at once cross: the host's own step back reaches the guest just
    -- after the guest's game stepped it on, and each takes the other's (prologue, stand: the guest walked
    -- into the hotel lobby, 700 -> 750; the host's game, far behind, warped its player there and went
    -- 700 -> 400; the guest went back to 400 and the host on to 750, and the story never moved again:
    -- the photos on the bed did nothing, 760 where a game alone is at 1100). A step back from the owner
    -- within 10 s of our own step on that flow is that crossing: kept ours, which the owner takes.
    if from_owner and ok and type(cur) == "number" and cur > value and story.own_val[hash] == cur
        and now() - (story.own_at[hash] or -100) < 10 then
        story.stats.crossed = (story.stats.crossed or 0) + 1
        say("story: kept your step %d on a flow (the host's %d crossed it)", cur, value)
        return
    end
    if not from_owner and ok and type(cur) == "number" and value > cur and not ext.story_manual and gim.opening(nil, hash) then -- (mod72)
        steps.held = steps.held or {}
        local h = steps.held[hash]
        if h == nil or value > h.v then
            steps.held[hash] = { v = value }
            ext.dbg("story: flow %d: the partner's %d waits, our own game is opening something (at %d)", hash, value, cur)
        end
        return
    end
    steps.push(hash, value, ok and type(cur) == "number" and cur > value) -- (mod54) one at a time
end

-- The game scene we're in: several scenes share a chapter folder (Chap3_03, Chap3_324 and Chap3_04
-- play in Chap3_0304), each with its own start. The jump's target (_JumpTargetMainSceneName): the
-- controller's _CurrentMainSceneName still names the scene before for a while after we're in.
story.scene_name = function()
    local ok, name = pcall(function()
        local c = sdk.get_managed_singleton("app.MainGameFlowManager"):get_field("_CurrentController")
        local t = c:get_field("_JumpTargetMainSceneName")
        if type(t) == "string" and t ~= "" then return t end
        return c:get_field("_CurrentMainSceneName")
    end)
    return ok and type(name) == "string" and name or ""
end

-- does that scene play in that folder? (its own name, or a folder in its _ActivateTable entry)
story.scene_fits = function(scene, folder)
    if scene == folder then return true end
    local ok, yes = pcall(function()
        local d = sdk.get_managed_singleton("app.MainGameFlowManager"):get_field("_CurrentController"):get_field("_ActivateTable")
        local list = d:call("get_Item", scene)
        for i = 0, list:call("get_Count") - 1 do
            if list:call("get_Item", i) == folder then return true end
        end
        return false
    end)
    return ok and yes
end

-- a scene that needs its own kind of jump: the last battle's (in the controller's
-- _BattleReadyTargetScene; a plain jump there hangs on a black load screen) and found footage
story.battle_ready = function(name)
    local ok, yes = pcall(function()
        local list = sdk.get_managed_singleton("app.MainGameFlowManager"):get_field("_CurrentController"):get_field("_BattleReadyTargetScene")
        for i = 0, list:call("get_Count") - 1 do
            if list:call("get_Item", i) == name then return true end
        end
        return false
    end)
    return ok and yes
end

-- one of the main game's scenes (a key of the controller's _ActivateTable: chapters, found footage,
-- ClearGame), not the title
story.is_scene = function(name)
    if name == nil or name == "" then return false end
    local ok, yes = pcall(function()
        return sdk.get_managed_singleton("app.MainGameFlowManager"):get_field("_CurrentController"):get_field("_ActivateTable"):call("ContainsKey", name)
    end)
    return ok and yes == true
end

local function jump_to_chapter(name)
    local mg = sdk.get_managed_singleton("app.MainGameFlowManager")
    local lf = level_flow()
    if mg == nil or lf == nil then return false end
    local battle, footage = story.battle_ready(name), name:match("^FF_") ~= nil
    ext.later(function()
        if battle then pcall(mg.call, mg, "set_IsBattleReadyJump(System.Boolean)", true) end
        if footage then pcall(mg.call, mg, "setFoundFootageJump(System.Boolean)", true) end
        pcall(mg.call, mg, "setOverrideNextJumpScene", name)
        pcall(lf.call, lf, "requestGameJump")
    end)
    story.stats.jumps = story.stats.jumps + 1
    story.jumped, ext.jumped = now(), now() -- (mod68) see ext.elev.tick: next to the partner once there
    if ext.fade_arm then ext.fade_arm() end
    say("going to %s", name)
    return true
end

-- "Chap3_0304" is a folder; if jumping to it doesn't work, try the chapter it belongs to ("Chap3_03")
local function chapter_jump_name(folder, tries)
    if tries % 2 == 0 then return folder end
    return folder:match("^(Chap%d+_%d%d)%d%d$") or folder
end

-- "Chap3_03" and "Chap3_0304" (the folder a player was made in) are the same chapter
local function same_chapter(a, b)
    return a == b or (a:match("^(Chap%d+_%d%d)") or a) == (b:match("^(Chap%d+_%d%d)") or b)
end

local function host_peer()
    if _G.re9coop_test_host then return _G.re9coop_test_host end -- dev bridge only
    local st_net = session.status
    return st_net and st_net.owner ~= st_net.me and peers[st_net.owner] or nil
end

story.jump = function(name) return jump_to_chapter(name) end

-- Our scene goes to the partner every 2 s (from the session tick: also with no player of ours). A host
-- in a scene with no player (the ending's Chap5_05, ClearGame) sends no poses, so the chapter follow
-- above never sees it: the guest goes by the host's scene (also when the guest has no player itself).
-- (mod63) Our flashlight. The player's light object may come after the player: looked for again, or the partner never
-- sees our light and nothing below works.
ext.torch_unit = function()
    if me.go == nil then return nil end
    if me.flashlight == nil then
        pcall(function()
            local c = me.go:call("get_Transform"):call("get_Child")
            while c do
                local cgo = c:call("get_GameObject")
                if cgo and cgo:call("get_Name") == "PlayerFlashLightController" then
                    me.flashlight = cgo:call("getComponent(System.Type)", TYPE_FLASHLIGHT)
                    break
                end
                c = c:call("get_Next")
            end
        end)
    end
    local ok, bb = pcall(function() return me.flashlight and me.flashlight:get_field("_OwnerLightBlackboardUnit") end)
    return ok and bb or nil
end
-- can the player switch it on? (has it, controls it, nothing of the story holds the switch)
ext.torch_free = function(bb)
    local ok, v = pcall(function()
        return bb:call("get_HasFlashLight") and bb:call("get_IsSelfControlFlashLight")
            and not bb:call("get_DisableSelfControlFlashLightByExternal") and not bb:call("get_IsDisableFlashLightSwitching")
    end)
    return ok and v == true
end
ext.torch_state = function(bb)
    local l = {}
    for _, n in ipairs({ "HasFlashLight", "IsSelfControlFlashLight", "DisableSelfControlFlashLightByExternal",
        "IsDisableFlashLightSwitching", "IsFlashLightControlBlocked", "UseFlashLight", "HasLighter" }) do
        local ok, v = pcall(bb.call, bb, "get_" .. n)
        l[#l + 1] = n .. "=" .. (ok and tostring(v) or "?")
    end
    local okl, on = pcall(function() return me.flashlight:get_field("_IsLighting") end)
    l[#l + 1] = "lit=" .. (okl and tostring(on) or "?")
    return table.concat(l, " ")
end
-- in the game's GUI update
ext.torch_fix = function(why)
    local bb = ext.torch_unit()
    if bb == nil then say("flashlight: this character has no light object") return end
    local before = ext.torch_state(bb)
    pcall(bb.call, bb, "set_HasFlashLight", true)
    pcall(bb.call, bb, "set_IsSelfControlFlashLight", true)
    pcall(bb.call, bb, "set_DisableSelfControlFlashLightByExternal", false)
    pcall(bb.call, bb, "set_IsDisableFlashLightSwitching", false)
    ext.dbg("flashlight (%s): %s -> %s", why, before, ext.torch_state(bb))
    say("flashlight: its switch is free again (%s)", why)
end
-- A partner of the same character right by us can use theirs and we can't, for 6 s: a story step that hands it out or
-- lets go of the switch didn't run here. Host and guest alike (only a guest without one was helped before).
ext.torch_tick = function(t, bb, free)
    local s = bb and ext.torch_state(bb) or "no light object"
    if s ~= ext.torch_said then
        ext.torch_said = s
        ext.dbg("flashlight: %s", s)
    end
    local near = false
    if bb and not free and not in_cutscene() and not me.down and not me.dead and (ext.settled == nil or ext.settled()) then
        for pid, p in pairs(peers) do
            local last = p.snaps and p.snaps[#p.snaps]
            if pid ~= LOOPBACK_ID and last and (p.light_bits or 0) & 4 ~= 0 and p.chapter == me.chapter
                and t - (p.last or 0) < 3 and p.appear and p.appear.kind == me.kind then
                local ok, d = pcall(function() return (last.pos - me.go:call("get_Transform"):call("get_Position")):length() end)
                if ok and d < 25 then near = true end
            end
        end
    end
    if not near then ext.torch_since = nil return end
    ext.torch_since = ext.torch_since or t
    if t - ext.torch_since >= 6 and t >= (ext.torch_next or 0) then
        ext.torch_next, ext.torch_since = t + 30, nil
        ext.later(function() ext.torch_fix("your partner can use theirs") end)
    end
end

story.scene_tick = function(t_now)
    if t_now < (story.scene_t or 0) then return end
    story.scene_t = t_now + 2
    local tbb = ext.torch_unit()
    local tfree = tbb ~= nil and ext.torch_free(tbb)
    pcall(ext.torch_tick, t_now, tbb, tfree)
    local mine = story.scene_name()
    -- with it whether we have the flashlight and the lighter (1, 2), and can switch it on (4, mod63)
    local okb, bits = pcall(function()
        local bb = me.flashlight and me.flashlight:get_field("_OwnerLightBlackboardUnit")
        if bb == nil then return 0 end
        return (bb:call("get_HasFlashLight") and 1 or 0) | (bb:call("get_HasLighter") and 2 or 0) | (tfree and 4 or 0)
    end)
    send_ctrl(string.pack("<Bs1s1B", MSG.SCENE, me.chapter, mine, okb and bits or 0))
    local hp = host_peer()
    -- a guest in a co-op playthrough whose game started right in the host's chapter (the host's world
    -- didn't come) never got the flashlight there: HasFlashLight false, its switching off. The host has
    -- it: so do we (once each time ours is missing). The same for Grace's lighter.
    local ok_f, fr = pcall(function() return ext.fresh end)
    if hp and hp.light_bits and ok_f and fr and fr.active and me.flashlight and okb then
        local want = hp.light_bits & ~bits & 3
        if want ~= 0 then
            ext.later(function()
                local bb = me.flashlight and me.flashlight:get_field("_OwnerLightBlackboardUnit")
                if bb == nil then return end
                if want & 1 ~= 0 and not bb:call("get_HasFlashLight") then
                    bb:call("set_HasFlashLight", true)
                    bb:call("set_IsSelfControlFlashLight", true)
                    bb:call("set_DisableSelfControlFlashLightByExternal", false)
                    bb:call("set_IsDisableFlashLightSwitching", false)
                    say("you have the flashlight too (the host has it)")
                end
                if want & 2 ~= 0 and not bb:call("get_HasLighter") then
                    bb:call("set_HasLighter", true)
                    say("you have the lighter too (the host has it)")
                end
            end)
        end
    end
    if not cfg.follow_host or hp == nil or hp.scene == nil or t_now - (hp.scene_t or 0) > 5 then story.bare = nil return end
    local host_bare, me_bare = hp.scene_chapter == "", me.chapter == "" or me.go == nil
    if not (host_bare or me_bare) or hp.scene == mine or not story.is_scene(hp.scene) or not story.is_scene(mine) or in_cutscene() then
        story.bare = nil
        return
    end
    local b = story.bare
    if b == nil or b.scene ~= hp.scene then
        story.bare = { scene = hp.scene, at = t_now + 10 }
    elseif t_now >= b.at then
        b.at = t_now + 40
        say("the host is in %s: following", hp.scene)
        jump_to_chapter(hp.scene)
    end
end

go_to_partner_chapter = function()
    local p = partner_to_follow and partner_to_follow()
    if p == nil or p.chapter == "" then return "no partner" end
    if p.chapter == me.chapter then return "you're already in " .. me.chapter end
    -- (mod68) not a second jump over the first (the button pressed twice, or with the automatic one)
    if now() - (story.jumped or -100) < 20 then return "already on the way, wait" end
    local f = story.follow
    f.tries, f.at = f.tries + 1, now() + 45
    local scene = p.scene_chapter == p.chapter and p.scene or ""
    if scene ~= "" and f.tries % 3 == 1 and story.scene_fits(scene, p.chapter) then
        jump_to_chapter(scene) -- the scene they're in: the folder alone may hold several
    else
        jump_to_chapter(chapter_jump_name(p.chapter, f.tries - 1))
    end
    return "going to " .. p.chapter
end

-- The partner's steps wait while our game is still setting a scene up (no player yet, a cutscene,
-- a fade): the host's whole-chapter catch-up applied while a co-op playthrough's chapter was still
-- loading moved its flows past the chapter's opening event, which then never ran: a black screen,
-- and no moving or looking around. Applied once we've been free for 3 s, they leave it alone.
story_ctrl = function(from, kind, data)
    if not world_shared() or not cfg.story_sync then return end
    if kind ~= MSG_STORY and kind ~= MSG.STORY_FWD then return end
    -- (mod52) The host's story counts. A guest's catch-up is never taken by the host (after the host loaded a
    -- save, 44 steps of the stuck story came back from the guest, 2026-12-22), only what the guest does as it
    -- happens. ext.story_manual: the menu's "Take my partner's story progress". ext.story_own (mod53): a step
    -- the guest's own game made in this very world and that got lost on the way (story_repair).
    local st_h = session.status
    if st_h and st_h.is_host and from ~= LOOPBACK_ID and not ext.story_manual and not ext.story_own
        and not ext.story_accept(from) -- (mod67)
        and (kind == MSG.STORY_FWD or (ext.old_world and ext.old_world(from))) then
        story.stats.refused = (story.stats.refused or 0) + 1
        return
    end
    -- (mod15) also held while our player is in an interaction or a scene of its own (putting an item in,
    -- a puzzle, a cutscene): a partner's step written into the flow that runs it moved the flow on under
    -- the event, which never ended, and our player stood frozen. Applied once it's over (2 minutes at most).
    if (ext.settled and not ext.settled()) or ext.story_hold() or ext.scene_starting() then
        if #story.wait < 4096 then story.wait[#story.wait + 1] = { data, from } end
        return
    end
    pcall(apply_story, data, from)
end

-- (mod45) a scene began in the last 3 s (perhaps from the step just applied): the rest of a batch waits
-- for its end. All were written in the same frame, moving the flow on under the scene that had just begun.
ext.scene_starting = function()
    return ext.cut ~= nil and now() - (ext.cut.started_t or -100) < 3
end

ext.story_hold = function()
    -- (mod24) only an interaction we began ourselves (an item put in, a puzzle) holds the partner's
    -- steps, 30 s at most: a lock the partner's own step started here waits on their next step, and
    -- holding that one froze us (a deadlock until the cap)
    -- (mod51) nor between two scenes of our own story (the first 25 s, should it wait for a partner's step)
    if ext.scene_chain and (ext.scene_chain() or 0) > 20 then return true end
    local busy = ext.player_busy and ext.player_busy() and now() - (ext.own_interact_t or -100) < 60
    if not busy then
        story.busy_since = nil
        return false
    end
    story.busy_since = story.busy_since or now()
    return now() - story.busy_since < 30
end

story_reset = function()
    -- (mod53) our player only read again (a view switch): the same world, so the steps that wait to go out or
    -- to be applied stay. A real load: our steps were the old world's.
    local out, wait = story.out, story.wait
    if not me.redetect_same then
        out, wait = {}, {}
        story.redo, story.own_at, story.own_val = {}, {}, {}
        story.steps.reset()
    end
    story.expect, story.out, story.full_done_for, story.full_synced, story.wait, story.again, story.agains = {}, out, nil, {}, wait, nil, {}
end

story_late = function(t_now)
    if cfg.story_sync then story.steps.tick(t_now) end -- (mod54) also alone: a mission left standing goes on
    if not world_shared() and not _G.re9coop_test_host then return end
    local st_net = session.status
    -- the lobby owner sends every flow that has moved, once per partner per chapter
    story.full_synced = story.full_synced or {}
    story.agains = story.agains or {}
    if cfg.story_sync then
        for pid, p in pairs(peers) do
            if pid ~= LOOPBACK_ID and p.chapter == me.chapter and #p.snaps > 0
                and not story.full_synced[pid] and ext.may_full_sync(st_net, pid) then
                story.full_synced[pid] = true
                story.full_sync_t = story.full_sync_t or {}
                story.full_sync_t[pid] = t_now
                local n = 0
                for hash, value in pairs(progress_list()) do
                    if value ~= 0 then
                        send_ctrl(string.pack("<Bs1I4i4", MSG.STORY_FWD, me.chapter, hash, value), pid)
                        n = n + 1
                    end
                end
                say("sent %d story steps to %s", n, p.name or "partner")
                story.stats.sent = story.stats.sent + n
                story.agains[pid] = { t_now + 15, t_now + 45 }
                if ext.send_pickups then
                    local np = ext.send_pickups(pid)
                    if np > 0 then say("sent %d pickups made here to %s", np, p.name or "partner") end
                end
            end
        end
        for pid, times in pairs(story.agains) do
            local p = peers[pid]
            if p == nil or p.chapter ~= me.chapter then
                story.agains[pid] = nil
            elseif times[1] and t_now >= times[1] then
                table.remove(times, 1)
                if #times == 0 then story.agains[pid] = nil end
                local n = 0
                for hash, value in pairs(progress_list()) do
                    if value ~= 0 then
                        send_ctrl(string.pack("<Bs1I4i4", MSG.STORY_FWD, me.chapter, hash, value), pid)
                        n = n + 1
                    end
                end
                story.stats.sent = story.stats.sent + n
            end
        end
    end
    if #story.wait > 0 and (((ext.settled == nil or ext.settled()) and not ext.story_hold())
        or (ext.cut and ext.cut.forced and me.go)) then -- (mod48) forced: see cut.watch_stuck
        local wait = story.wait
        story.wait = {}
        ext.later(function()
            for _, d in ipairs(wait) do
                if ext.scene_starting() then -- (mod45)
                    story.wait[#story.wait + 1] = d
                else
                    pcall(apply_story, d[1], d[2])
                end
            end
        end)
        say("caught up with %d story steps from your partner", #wait)
    end
    if t_now >= story.redo_t and next(story.redo) then
        story.redo_t = t_now + 1
        local flows
        for hash, o in pairs(story.redo) do
            if t_now >= o.t then
                flows = flows or progress_list()
                if flows[hash] ~= o.v or o.n > 2 then
                    story.redo[hash] = nil -- it has moved on since, or said enough
                else
                    story.out[#story.out + 1] = string.pack("<Bs1I4i4", MSG_STORY, me.chapter, hash, o.v)
                    o.n, o.t = o.n + 1, t_now + 11
                end
            end
        end
    end
    if #story.out > 0 then
        local out = story.out
        story.out = {}
        for _, blob in ipairs(out) do send_ctrl(blob) end
        story.stats.sent = story.stats.sent + #out
    end
    -- follow the host into its chapter (never mid-newgame setup or right on arrival before the scene settles)
    local hp = host_peer()
    local f = story.follow
    -- (mod62) the chapter we came from: a host still in it is behind us, not ahead
    if me.chapter ~= "" and f.seen ~= me.chapter then f.prev, f.seen = f.seen, me.chapter end
    local fresh_starting = ext.fresh and ext.fresh.active and ext.fresh.phase == "starting"
    if cfg.follow_host and hp and hp.chapter ~= "" and me.chapter ~= "" and not same_chapter(hp.chapter, me.chapter)
        and not fresh_starting and t_now - (me.loaded_at or 0) >= 8
        and #hp.snaps > 0 and t_now - hp.last < 3 and not in_cutscene() then
        if f.target ~= hp.chapter then
            -- (mod62) was 5 s: the jump cut off the chapter change our own game was making (its scene, and what the
            -- character carries there), and a guest who got there first was pulled back into the old chapter
            local wait = f.prev and same_chapter(f.prev, hp.chapter) and 60 or 20
            f.target, f.at, f.tries = hp.chapter, t_now + wait, 0
            say("the host is in %s: following in %d s if the game doesn't go by itself", hp.chapter, wait)
        elseif t_now >= f.at then
            -- the host's own scene first (the folder alone may hold several), then the folder's names
            local scene = hp.scene_chapter == hp.chapter and hp.scene or ""
            if scene ~= "" and f.tries % 3 == 0 and story.scene_fits(scene, hp.chapter) then
                jump_to_chapter(scene)
            else
                jump_to_chapter(chapter_jump_name(f.target, f.tries))
            end
            f.tries = f.tries + 1
            f.at = t_now + 25 -- if we're still not there by then, try the other name
        end
    elseif f.target and (hp == nil or same_chapter(hp.chapter, me.chapter)) then
        f.target = nil
    end
end
end

-------------------------------------------------------------------------------------------------
-- shared item box
-------------------------------------------------------------------------------------------------
-- The item boxes (app.Inventory of board type ItemBox or ShareItemBox, a 1 x 100 list) hold the same
-- things in both games, so what one player puts in, the other can take out. Twice a second each box
-- is read (getPanelStates: item, count, loaded ammo) and what changed since the last look goes to
-- the partner as operations: "+panel" (put in) and "-panel" (taken out). The partner's game does the
-- same to its box (addPanel + reloadDirect for a gun's ammo, removePanel), but not while that player
-- has a box open: then it waits until they close it. Operations never lose an item: if both players
-- take the same thing at the same moment, both get it. On joining, the lobby owner sends its boxes;
-- the guest's game puts in what it lacks and sends back what the owner lacks.
-- Only changes made while the player uses an item box are sent (its GmItemBoxV2 isn't idle, or the
-- box screen's GuiItemBoxModel is at work): the game also fills boxes itself when a chapter starts,
-- and both games do that on their own.
local box
do
local BOX_BOARDS = { [1] = true, [2] = true } -- app.InventoryType: ItemBox, ShareItemBox
local SIG_ADD = "addPanel(app.ItemID, System.Int32, via.Int2, app.InventoryPanelRotateType, app.ItemStockChangedEventType)"
local SIG_CAN_ADD = "canAddPanel(app.ItemID, System.Int32, via.Int2, app.InventoryPanelRotateType)"
local SIG_REMOVE = "removePanel(app.Inventory.PanelKey, app.ItemStockChangedEventType)"
local SIG_RELOAD = "reloadDirect(app.Inventory.PanelKey, System.Int32, app.ItemID)"
local T_ITEM_ID = sdk.find_type_definition("app.ItemID")
local T_INT2 = sdk.find_type_definition("via.Int2")
local TYPE_BOX_GIMMICK = sdk.typeof("app.GmItemBoxV2")
local FLAG_OPS, FLAG_JOIN = 0, 1
-- the stock event our box changes carry: "moved", as when the game's box moves an item
local EVENT_MOVED = sdk.find_type_definition("app.ItemStockChangedEventType"):get_field("Moved"):get_data(nil)
if EVENT_MOVED then EVENT_MOVED:add_ref_permanent() end

box = {
    known = {},         -- box key ("User00/1") -> { panel -> count } as we last saw it
    queue = {},         -- { {key, ops}, ... } from the partner, waiting for our box to be closed
    next_scan = 0,
    gimmicks = {}, gimmicks_t = 0, gimmicks_chapter = "",
    full_done_for = nil,
    applying = false,
    my_takes = {},      -- "box key|panel" -> when we took that out (both taking it: see apply_ops)
    stats = { sent = 0, applied = 0, races = 0 },
}

local function box_inventories()
    local m = sdk.get_managed_singleton("app.InventoryManager")
    local d = m and m:get_field("_Inventories")
    local entries = d and d:get_field("_entries")
    local n = d and d:get_field("_count") or 0
    local out = {}
    if entries == nil then return out end
    for i, e in ipairs(elements(entries) or {}) do
        if i > n then break end
        local inv = (e:get_field("hashCode") or -1) >= 0 and e:get_field("value") or nil
        local k = inv and inv:get_field("_InventoryKey")
        local board = k and k:get_field("_BoardType")
        local user = k and k:get_field("_User")
        if board and BOX_BOARDS[board] and user and not k:get_field("_IsTemporal") then
            local ok, uname = pcall(user.call, user, "ToString")
            if ok and uname then out[uname .. "/" .. board] = inv end
        end
    end
    return out
end

-- A panel as "item|count|rotation|ammo:count,...@x,y": the part before "@" is what panels are matched
-- by (a box may move its panels around), the slot is only where we try to put it.
local function panel_entry(st)
    local id = st:call("get_ItemID")
    local name = id and id:get_field("_Name")
    if not name then return nil end
    local loads = {}
    local li = st:call("get_LoadingItems")
    for _, c in ipairs(elements(li) or {}) do
        local ad = c:get_field("_AmountData")
        local an, as = ad and ad:get_field("_ItemID"), ad and ad:get_field("_Stock")
        if an and as and as > 0 then loads[#loads + 1] = an .. ":" .. as end
    end
    local p = st:call("get_Position")
    return string.format("%s|%d|%d|%s@%d,%d", name, st:call("get_Stock") or 0, st:call("get_RotateType") or 0,
        table.concat(loads, ","), p and p.x or 0, p and p.y or 0)
end

local function ident(e) return e:match("^[^@]*") end

-- { {e = entry, id = ident, key = PanelKey}, ... } and { ident -> count }
local function read_box(inv)
    local list, counts = {}, {}
    local states = elements(inv:call("getPanelStates"))
    -- an unreadable box must not look empty (that would take everything out of the partner's box)
    if states == nil then error("unreadable box") end
    for _, st in ipairs(states) do
        local e = panel_entry(st)
        if e then
            local id = ident(e)
            list[#list + 1] = { e = e, id = id, key = st:call("get_Key") }
            counts[id] = (counts[id] or 0) + 1
        end
    end
    return list, counts
end

local function pack_box(key, flag, ops)
    local t = { string.pack("<Bs1BH", MSG.BOX, key, flag, #ops) }
    for _, op in ipairs(ops) do t[#t + 1] = string.pack("<s2", op) end
    return table.concat(t)
end

local function item_id(name)
    local f = T_ITEM_ID:get_field(name)
    if f == nil then return nil end
    local ok, v = pcall(f.get_data, f, nil)
    return ok and v or nil
end

local function int2(x, y)
    local v = ValueType.new(T_INT2)
    v.x, v.y = x, y
    return v
end

-- where a panel can go: its own slot if free, else the first free one
local function free_slot(inv, id, stock, rot, x, y)
    local ok, can = pcall(inv.call, inv, SIG_CAN_ADD, id, stock, int2(x, y), rot)
    if ok and can then return int2(x, y) end
    local size = inv:get_field("_UnlockSlotSize")
    for yy = 0, (size and size.y or 100) - 1 do
        for xx = 0, (size and size.x or 1) - 1 do
            ok, can = pcall(inv.call, inv, SIG_CAN_ADD, id, stock, int2(xx, yy), rot)
            if ok and can then return int2(xx, yy) end
        end
    end
    return nil
end

local function add_entry(inv, e)
    local name, stock, rot, loads, x, y = e:match("^([^|]+)|(-?%d+)|(%d+)|([^@]*)@(-?%d+),(-?%d+)$")
    local id = name and item_id(name)
    if id == nil then return false end
    stock, rot = tonumber(stock), tonumber(rot)
    local pos = free_slot(inv, id, stock, rot, tonumber(x), tonumber(y))
    if pos == nil then return false end
    local ok, key = pcall(inv.call, inv, SIG_ADD, id, stock, pos, rot, EVENT_MOVED)
    if not ok or key == nil then return false end
    for an, as in loads:gmatch("([^:,]+):(%d+)") do
        local aid = item_id(an)
        if aid then pcall(inv.call, inv, SIG_RELOAD, key, tonumber(as), aid) end
    end
    return true
end

local function apply_ops(inv, ops, key)
    local list = read_box(inv)
    for _, op in ipairs(ops) do
        local sign, body = op:sub(1, 1), op:sub(2)
        if sign == "-" then
            local found = false
            for i, x in ipairs(list) do
                if x.id == body then
                    pcall(inv.call, inv, SIG_REMOVE, x.key, EVENT_MOVED)
                    table.remove(list, i)
                    found = true
                    break
                end
            end
            if not found and key then box.race(key, body) end
        elseif sign == "+" and not add_entry(inv, body) then
            say("couldn't put %s in the box", body:match("^[^|]*"))
        end
    end
    box.stats.applied = box.stats.applied + 1
end

-- The partner took out what isn't in our box any more because we took it out too, a moment ago:
-- both got it. The lobby owner keeps it; the guest's copy goes from their hands (the same panel,
-- if it is still there as it came out of the box).
box.race = function(key, body)
    local mine = box.my_takes[key .. "|" .. body]
    if mine == nil or now() - mine > 10 then return end
    box.my_takes[key .. "|" .. body] = nil
    box.stats.races = box.stats.races + 1
    local item = body:match("^[^|]*")
    local st_net = session.status
    if st_net and st_net.is_host then
        say("you and your partner took %s from the box at the same time: it's yours", item)
        return
    end
    local user = key:match("^(.-)/")
    local m = sdk.get_managed_singleton("app.InventoryManager")
    local d = m and m:get_field("_Inventories")
    local n = d and d:get_field("_count") or 0
    for i, e in ipairs(elements(d and d:get_field("_entries")) or {}) do
        if i > n then break end
        local inv = (e:get_field("hashCode") or -1) >= 0 and e:get_field("value") or nil
        local k = inv and inv:get_field("_InventoryKey")
        local u = k and k:get_field("_User")
        if k and k:get_field("_BoardType") == 0 and not k:get_field("_IsTemporal") and u and u:call("ToString") == user then
            for _, x in ipairs(read_box(inv)) do
                if x.id == body then
                    pcall(inv.call, inv, SIG_REMOVE, x.key, EVENT_MOVED)
                    say("your partner took %s from the box first: it's theirs", item)
                    return
                end
            end
        end
    end
    say("you and your partner both took %s from the box", item)
end

-- what changed in a box since we last looked, as operations
local function diff_ops(old, list, counts)
    local ops, seen = {}, {}
    for _, x in ipairs(list) do
        seen[x.id] = (seen[x.id] or 0) + 1
        if seen[x.id] > (old[x.id] or 0) then ops[#ops + 1] = "+" .. x.e end
    end
    for id, c in pairs(old) do
        for _ = (counts[id] or 0) + 1, c do ops[#ops + 1] = "-" .. id end
    end
    return ops
end

-- the box screen at work
(function()
    for _, m in ipairs(sdk.find_type_definition("app.GuiItemBoxModel"):get_methods()) do
        if ({ setup = 1, canStore = 1, collectHasItem = 1, makeItemData = 1, applySort = 1, tryGroundItem = 1, makeFloatHandle = 1 })[m:get_name()] then
            sdk.hook(m, function() box.used_t = now() end, nil)
        end
    end
    local T_INV = sdk.find_type_definition("app.Inventory")
    local function on_inv_touch(args)
        if box.applying or not world_shared() then return end
        local inv = sdk.to_managed_object(args[2])
        local k = inv and inv:get_field("_InventoryKey")
        local board = k and k:get_field("_BoardType")
        if board and BOX_BOARDS[board] and not k:get_field("_IsTemporal") then
            box.used_t = now()
        end
    end
    for _, sig in ipairs({
        SIG_ADD,
        "addPanel(app.ItemAmountData, via.Int2, app.InventoryPanelRotateType, app.ItemStockChangedEventType)",
        SIG_REMOVE,
        "placePanel(app.Inventory.PanelItemInfo)",
        "pickPanel(app.Inventory.PanelItemInfo)",
    }) do
        local m = T_INV and T_INV:get_method(sig)
        if m then sdk.hook(m, on_inv_touch, nil) end
    end
end)()

-- true while one of the item boxes here is in use (its menu may be open)
local function box_in_use(t_now)
    if t_now >= box.gimmicks_t or box.gimmicks_chapter ~= me.chapter then
        box.gimmicks_t, box.gimmicks_chapter = t_now + 5, me.chapter
        box.gimmicks = world.scene_components(TYPE_BOX_GIMMICK)
    end
    for _, g in ipairs(box.gimmicks) do
        local ok, idle = pcall(g.call, g, "get_IsStepTypeNone")
        local okh, handle = pcall(g.get_field, g, "_GuiItemBoxHandle")
        if (ok and idle == false) or (okh and handle ~= nil) then
            box.used_t = t_now
            return true
        end
    end
    return false
end

-- the lobby owner's box as we join: put in what we lack, send back what it lacks
local function join_merge(key, inv, entries, from)
    local list, counts = read_box(inv)
    local mine, ops_here, ops_there = {}, {}, {}
    for id, c in pairs(counts) do mine[id] = c end
    for _, e in ipairs(entries) do
        local id = ident(e)
        if (mine[id] or 0) > 0 then mine[id] = mine[id] - 1 else ops_here[#ops_here + 1] = "+" .. e end
    end
    for _, x in ipairs(list) do
        if (mine[x.id] or 0) > 0 then
            mine[x.id] = mine[x.id] - 1
            ops_there[#ops_there + 1] = "+" .. x.e
        end
    end
    -- a guest in a co-op playthrough takes the owner's box as it is: what the new game put in theirs
    -- (a chapter's starting things) goes, nothing goes back
    -- (mod43) only on the first merge after a load: on a rejoin mid-play it deleted what the guest had put
    -- in the box for both players
    if ext.fresh and ext.fresh.active and ext.fresh.box_join_load ~= me.loaded_at then
        ext.fresh.box_join_load = me.loaded_at
        for _, x in ipairs(list) do
            if (mine[x.id] or 0) > 0 then
                mine[x.id] = mine[x.id] - 1
                pcall(inv.call, inv, SIG_REMOVE, x.key, EVENT_MOVED)
            end
        end
        ops_there = {}
    end
    if #ops_here > 0 then apply_ops(inv, ops_here) end
    if #ops_there > 0 then send_ctrl(pack_box(key, FLAG_OPS, ops_there), from) end
    say("item box %s: got %d, sent %d", key, #ops_here, #ops_there)
end

ext.box_ctrl = function(from, kind, data)
    -- our own echo (self test) would put everything in twice
    if from == LOOPBACK_ID or not world_shared() or not cfg.box_sync then return end
    local _, key, flag, n, pos = string.unpack("<Bs1BH", data)
    local ops = {}
    for i = 1, n do ops[i], pos = string.unpack("<s2", data, pos) end
    if #box.queue < 256 then box.queue[#box.queue + 1] = { key = key, flag = flag, ops = ops, from = from } end
end

ext.box_reset = function()
    box.gimmicks, box.gimmicks_t = {}, 0
    box.known, box.my_takes = {}, {} -- the next scene starts from what its boxes hold
end

box.late = function(t_now)
    if not world_shared() or not cfg.box_sync or EVENT_MOVED == nil or t_now < box.next_scan then return end
    box.next_scan = t_now + 0.5
    local invs = box_inventories()
    -- our own changes first, so the partner's below aren't taken for ours (sent only when the player
    -- used a box just now)
    local in_use = box_in_use(t_now) or t_now - (box.used_t or -10) < 10
    for key, inv in pairs(invs) do
        local okb, list, counts = pcall(read_box, inv) -- (mod41) one unreadable box stopped all box sync
        local old = box.known[key]
        if okb then box.known[key] = counts end
        if okb and old and in_use then
            local ops = diff_ops(old, list, counts)
            if #ops > 0 then
                send_ctrl(pack_box(key, FLAG_OPS, ops))
                box.stats.sent = box.stats.sent + 1
                for _, op in ipairs(ops) do
                    if op:sub(1, 1) == "-" then box.my_takes[key .. "|" .. op:sub(2)] = t_now end
                end
            end
        end
    end
    -- the partner's, when no box is open here
    if #box.queue > 0 and not box_in_use(t_now) and t_now - (box.used_t or -10) > 0.5 then
        local queue = box.queue
        box.queue = {}
        for _, m in ipairs(queue) do
            local inv = invs[m.key]
            if inv then
                local ok, err
                box.applying = true
                if m.flag == FLAG_JOIN then
                    ok, err = pcall(join_merge, m.key, inv, m.ops, m.from)
                else
                    ok, err = pcall(apply_ops, inv, m.ops, m.key)
                end
                box.applying = false
                if not ok and tostring(err):find("unreadable", 1, true) then
                    box.queue[#box.queue + 1] = m -- nothing was applied: next time
                else
                    if not ok then ext.fault("box error", err) end
                    local _, counts = read_box(inv)
                    box.known[m.key] = counts
                end
            end
        end
    end
    -- the lobby owner sends its boxes once to each partner who joins
    local st_net = session.status
    box.full_synced = box.full_synced or {}
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and #p.snaps > 0 and not box.full_synced[pid] and ext.may_full_sync(st_net, pid) then
            box.full_synced[pid] = true
            for key, inv in pairs(invs) do
                local entries = {}
                for _, x in ipairs((read_box(inv))) do entries[#entries + 1] = x.e end
                send_ctrl(pack_box(key, FLAG_JOIN, entries), pid)
                box.stats.sent = box.stats.sent + 1
            end
        end
    end
end

-- Boxes are read and changed only inside the game's GUI update (GuiAutoSaveFlowController.update runs
-- every frame), where the game's own item box moves items: changing an inventory from REFramework's
-- frame callbacks crashed the game a moment later on one of its worker threads. The partner's gimmick
-- changes are applied here too.
local M_GUI_UPDATE = sdk.find_type_definition("app.GuiAutoSaveFlowController"):get_method("update")
if M_GUI_UPDATE then
    sdk.hook(M_GUI_UPDATE, function()
        local ok, err = pcall(box.late, now())
        if not ok then ext.fault("item box error", err) end
        ok, err = pcall(gim.gui_tick)
        if not ok then ext.fault("gimmick error", err) end
        if ext.foes_gui then -- (mod44) hits, deaths and spawns of shared enemies
            ok, err = pcall(ext.foes_gui)
            if not ok then ext.fault("enemy error", err) end
        end
        if #ext.jobs > 0 then
            local jobs = ext.jobs
            ext.jobs = {}
            for _, fn in ipairs(jobs) do
                ok, err = pcall(fn)
                if not ok then ext.fault("error", err) end
            end
        end
        if ext.life_gui then
            ok, err = pcall(ext.life_gui)
            if not ok then ext.fault("grab error", err) end
        end
        if ext.recipes_gui then
            ok, err = pcall(ext.recipes_gui)
            if not ok then ext.fault("recipe error", err) end
        end
        if ext.cut_gui then
            ok, err = pcall(ext.cut_gui)
            if not ok then ext.fault("cutscene error", err) end
        end
        if ext.keys_gui then
            ok, err = pcall(ext.keys_gui)
            if not ok then ext.fault("key item error", err) end
        end
    end, nil)
end

box.read_box, box.panel_entry, box.add_entry = read_box, panel_entry, add_entry
box.remove_panel = function(inv, key) return pcall(inv.call, inv, SIG_REMOVE, key, EVENT_MOVED) end
-- dev
box.box_inventories, box.pack_box = box_inventories, pack_box
end

-------------------------------------------------------------------------------------------------
-- crafting recipes
-------------------------------------------------------------------------------------------------
-- A recipe one player unlocks (a recipe file, the microscope's blood analysis) is unlocked for both.
-- The analysis only runs on the solver's side, and the partner's microscope then shows it done, so
-- the partner could never get those recipes. Each game sends the names of its unlocked recipes when
-- that list grows (and once to a partner who shows up); the other unlocks the ones it lacks, inside
-- the game's GUI update.
do
local T_RECIPE_ID = sdk.find_type_definition("app.CraftRecipeID")
local SIG_UNSEAL = "unsealCraftRecipe(app.CraftRecipeID, System.Boolean)"
local recipes = { n = -1, t = 0, peer = nil, pending = nil, stats = { sent = 0, applied = 0 } }
ext.recipes = recipes

local function recipe_set()
    local im = sdk.get_managed_singleton("app.ItemManager")
    return im, im and im:get_field("_UnlockedCraftRecipeIDSet")
end

local function recipe_names(set)
    local out = {}
    local en = set:call("GetEnumerator")
    while en:call("MoveNext") do
        local v = en:call("get_Current")
        local name = v and v:call("ToString")
        if name then out[#out + 1] = name end
    end
    return out
end

ext.recipes_late = function(t_now)
    if not world_shared() or not cfg.recipe_sync or t_now < recipes.t then return end
    recipes.t = t_now + 2
    local _, set = recipe_set()
    if set == nil then return end
    local n = set:call("get_Count")
    recipes.synced = recipes.synced or {}
    local need = (n ~= recipes.n)
    if not need then
        for pid, p in pairs(peers) do
            if pid ~= LOOPBACK_ID and #p.snaps > 0 and not recipes.synced[pid] then need = true break end
        end
    end
    if not need then return end
    recipes.n = n
    if n == 0 then return end
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and #p.snaps > 0 then recipes.synced[pid] = true end
    end
    local t = { "" }
    local count = 0
    for _, name in ipairs(recipe_names(set)) do
        if count < 1000 then t[#t + 1] = string.pack("<s1", name) count = count + 1 end
    end
    t[1] = string.pack("<BH", MSG.RECIPES, count)
    send_ctrl(table.concat(t))
    recipes.stats.sent = recipes.stats.sent + 1
end

ext.recipes_ctrl = function(_, _, data)
    if not world_shared() or not cfg.recipe_sync then return end
    local _, n, pos = string.unpack("<BH", data)
    local names = {}
    for _ = 1, n do
        local name
        name, pos = string.unpack("<s1", data, pos)
        names[#names + 1] = name
    end
    recipes.pending = names
end

ext.recipes_gui = function()
    local names = recipes.pending
    if names == nil then return end
    recipes.pending = nil
    local im, set = recipe_set()
    if set == nil then return end
    local have = {}
    for _, name in ipairs(recipe_names(set)) do have[name] = true end
    local added = 0
    for _, name in ipairs(names) do
        local f = not have[name] and T_RECIPE_ID:get_field(name)
        local id = f and f:get_data(nil)
        if id and pcall(im.call, im, SIG_UNSEAL, id, true) then added = added + 1 end
    end
    if added > 0 then
        recipes.stats.applied = recipes.stats.applied + added
        say("%d crafting recipe(s) from your partner", added)
    end
end
end

-------------------------------------------------------------------------------------------------
-- cutscenes together
-------------------------------------------------------------------------------------------------
-- A cutscene one player skips is skipped in the partner's game too when it plays the same one: the
-- game's own TimelineEventMediator.skip (what the pause menu's "skip" calls), matched by the event's
-- TimelineEventId. The partner's skip may come just before ours starts: it waits 5 s for it.
do
local T_MEDIATOR = "app.TimelineEventMediator" -- the story section's is local to it
local cut = { pending = nil, until_t = 0, replaying = false, fade_check = nil, stats = { sent = 0, applied = 0 } }
ext.cut = cut

local function mediator()
    return sdk.get_managed_singleton(T_MEDIATOR)
end

-- the id of the cutscene playing here, or nil
local function current_event(m)
    local list = m and m:get_field("_ActiveEvents")
    local n = list and list:call("get_Count") or 0
    for i = 0, n - 1 do
        local e = list:call("get_Item", i)
        local ok, id = pcall(e.get_field, e, "<TimelineEventId>k__BackingField")
        if ok and id then return id end
    end
    return nil
end
cut.current_event = current_event

sdk.hook(sdk.find_type_definition(T_MEDIATOR):get_method("skip(System.Object)"), function()
    if cut.replaying or ext.cut_quiet or not cfg.skip_together or not world_shared() then return end
    local id = current_event(mediator())
    if id then
        send_ctrl(string.pack("<Bs1i4", MSG.CUTSCENE, me.chapter, id))
        cut.stats.sent = cut.stats.sent + 1
    end
end, nil)

-- A story cutscene (started by a level flow object, "Simple_CutScene_Progress...") that plays in one
-- game plays in the other too. The partner's game gets the flow step that starts it, its object comes
-- on, but its tree never runs (the last boss's death scene played in the host's game only, whoever
-- ran the boss): the game that plays it sends its id, the other plays it with the same arguments 3 s
-- later unless it has played it itself by then. Its flow steps come from the game that played it.
local M_PLAY = sdk.find_type_definition(T_MEDIATOR):get_method("play(app.TimelineEventDefine.ID, System.Int32, System.String, System.Boolean, "
    .. "app.cs1cnm.EventHandler`2<System.Object,app.TimelineEventMediatorRequestArgs>, app.cs1cnm.EventHandler`2<System.Object,app.TimelineEventMediatorRequestArgs>)")
cut.played = {} -- event id -> when it started here
-- With three players each game's own story started the same scene later than the copy it had played
-- (more than 10 s for a long one), sent it again, and the others played it again: in the prologue's
-- flashback every scene played several times for everyone, and after it all three stood frozen
-- (v0.17.0 tester, 3 players, FF_01 -> Chap1_01). A scene played here in the last 10 minutes (ours or a
-- copy) isn't played again from a partner's word; our story starting one we've had as a copy is skipped
-- at once (the game's own skip: the story gets its end) and not sent.
cut.REPLAY_WINDOW = 600
cut.dup_skip = nil -- { id, till }: our own start of a scene we've had as a copy

-- (mod16) every story cutscene either game played, kept in a file (last 40), so one that never played
-- here (the partner's game had it, ours got stuck before it) can be played by hand from the menu
cut.SEEN_FILE = "re9coop_cutscenes.json"
cut.seen = nil
cut.RUN = tostring(os.time()) -- (mod46) this run of the game, see the menu's list
cut.load_seen = function()
    if cut.seen then return cut.seen end
    local ok, s = pcall(fs.read, cut.SEEN_FILE)
    local okj, d = pcall(json.load_string, ok and s or "")
    cut.seen = (okj and type(d) == "table") and d or {}
    return cut.seen
end
cut.remember = function(id, n, label, b, who)
    local list = cut.load_seen()
    for i = #list, 1, -1 do if list[i].id == id and list[i].chapter == me.chapter then table.remove(list, i) end end
    list[#list + 1] = { id = id, n = n, label = label, b = b, chapter = me.chapter, who = who, t = os.date("%m-%d %H:%M"), run = cut.RUN }
    while #list > 40 do table.remove(list, 1) end
    pcall(fs.write, cut.SEEN_FILE, json.dump_string(list))
end
if M_PLAY then
    sdk.hook(M_PLAY, function(args)
        local id = int32(sdk.to_int64(args[3]))
        local t = now()
        local copied = cut.copied and cut.copied[id]
        cut.played[id] = t
        -- (mod45) for the story's wait and the black screen watch
        cut.started_t, cut.jump = t, false
        cut.own, cut.asked = not cut.mirroring, { id = id, t = t } -- (mod51) see ext.scene_chain
        ext.dbg("scene %d starts here (%s)", id, cut.mirroring and "a copy, or by hand" or "our own story")
        pcall(function()
            local l = sdk.to_managed_object(args[5]):call("ToString")
            cut.jump = type(l) == "string" and l:find("GameJump", 1, true) ~= nil
        end)
        if cut.mirroring or not world_shared() then return end
        if copied and t - copied < cut.REPLAY_WINDOW then
            -- (mod26) our story starting the copy we're watching right now (the partner's step came just
            -- after the copy began) is the same scene, not a repeat: it was skipped a moment after it
            -- began and only the partner saw it. Only a start after the copy has ended is a repeat.
            local m = mediator()
            local playing_it = m and current_event(m) == id
            -- (mod55) nor one within 2 minutes, unless the copy has played to its end here
            local done = cut.copy_done and (cut.copy_done[id] or -1) >= copied
            if playing_it or (t - copied < 120 and not done) then return end
            cut.dup_skip = { id = id, till = t + 10 }
            return
        end
        cut.sent_at = cut.sent_at or {}
        if cut.sent_at[id] and t - cut.sent_at[id] < cut.REPLAY_WINDOW then return end -- a retry: the partners have it
        local ok, label = pcall(function() return sdk.to_managed_object(args[5]):call("ToString") end)
        if ok and type(label) == "string" and label:find("CutScene") and #label < 200 then
            pcall(cut.remember, id, int32(sdk.to_int64(args[4])), label, sdk.to_int64(args[6]) & 1 == 1, "you")
            send_ctrl(string.pack("<Bs1i4i4s2B", MSG.CUT_PLAY, me.chapter, id, int32(sdk.to_int64(args[4])), label, sdk.to_int64(args[6]) & 1))
            cut.stats.sent, cut.sent_at[id] = cut.stats.sent + 1, t
        end
    end, nil)
end

ext.cut_ctrl = function(from, kind, data)
    if not world_shared() then return end
    if kind == MSG.CUT_PLAY then
        local _, chapter, id, n, label, b = string.unpack("<Bs1i4i4s2B", data)
        ext.dbg("scene %d started in the partner's game (%s)", id, chapter)
        cut.partner_play = cut.partner_play or {}
        cut.partner_play[id] = now()
        if chapter == me.chapter then
            cut.mirror = { id = id, n = n, label = label, b = b == 1, at = now() + 3, sent = now(), from = from }
            -- where the partner stood as it started (in it, the scene moves their character)
            pcall(function()
                local p = peers[from]
                local sn = p and p.snaps
                for i = #sn, 1, -1 do
                    if (sn[i].flags or 0) & FLAG_CUTSCENE == 0 then
                        cut.mirror.pos, cut.mirror.rot = sn[i].pos + sn[i].rot * Vector3f.new(0, 0, -1.0), sn[i].rot
                        break
                    end
                end
                if cut.mirror.pos == nil and sn and #sn > 0 then cut.mirror.pos, cut.mirror.rot = sn[#sn].pos, sn[#sn].rot end
            end)
            local p = peers[from]
            pcall(cut.remember, id, n, label, b == 1, p and p.name or "partner")
        end
        return
    end
    if not cfg.skip_together then return end
    local _, chapter, id = string.unpack("<Bs1i4", data)
    if chapter == me.chapter then cut.pending, cut.until_t = id, now() + 5 end
end

ext.cut_play_saved = function(e)
    local m = mediator()
    if m == nil or me.go == nil or m:call("get_IsPlayingCutScene") then
        say("can't play a cutscene right now (one is playing, or you're not in the game)")
        return
    end
    -- (mod46) one just asked for takes a moment to show as playing: a second click started another scene on
    -- top of it (351210 and 351800 0.5 s apart, 2026-12-22)
    if now() - (cut.started_t or -100) < 10 then
        say("a cutscene was started a moment ago: wait 10 s before playing another")
        return
    end
    if ext.chain_says_wait() then return end -- (mod51)
    cut.mirroring = true
    local ok, err = pcall(M_PLAY.call, M_PLAY, m, e.id, e.n, e.label, e.b, nil, nil)
    cut.mirroring = false
    say(ok and "playing the cutscene %s" or "couldn't play the cutscene %s: " .. tostring(err), e.label)
end

-- (mod46) A scene that never ends here: while it plays, the partner's steps wait for its end, and it may be
-- waiting for one of them. When a partner has seen the same scene to its end and ours has run 45 s longer
-- than theirs, it's skipped the game's own way (so the story gets its end).
cut.watch_stuck = function(t)
    if t < (cut.stuck_t or 0) then return end
    cut.stuck_t = t + 0.5
    for _, p in pairs(peers) do
        local live = t - (p.last or 0) < 2 and p.chapter == me.chapter
        local inside = live and (p.flags or 0) & FLAG_CUTSCENE ~= 0
        if not live then
            p.cut_from, p.cut_len = nil, nil
        elseif inside then
            p.cut_from, p.cut_len = p.cut_from or t, nil
        elseif p.cut_from then
            p.cut_len, p.cut_began, p.cut_from = t - p.cut_from, p.cut_from, nil
        end
    end
    local m = mediator()
    local id = m and me.go and m:call("get_IsPlayingCutScene") and current_event(m) or nil
    -- (mod51) asked for and never seen playing: written down (351910, 2026-12-22)
    -- (mod56) nor one asked for on the way into a chapter: that load takes minutes (410200, 2026-12-22), and the
    -- rescue below would have lifted its black screen
    if me.go == nil then cut.asked = nil end
    local ask = cut.asked
    local begun = ask and id == ask.id
    if ask and id and not begun then -- (mod55) one that never began may stand before it in the list
        pcall(function()
            local list = m:get_field("_ActiveEvents")
            for i = 0, list:call("get_Count") - 1 do
                local e = list:call("get_Item", i)
                if e:get_field("<TimelineEventId>k__BackingField") == ask.id then begun = true end
            end
        end)
    end
    if begun then
        cut.asked = nil
    elseif ask and t - ask.t > 10 and not ask.told then
        ask.told = true
        ext.dbg("scene %d was asked for 10 s ago and isn't playing", ask.id)
        if cfg.debug_log and ext.stuck_report then ext.stuck_report(string.format("scene %d never began to play", ask.id)) end
        -- (mod55) loaded and waiting (351800 / 351910: play state 5, wanted 8) with our player still held by
        -- somebody from before: that one lets go, the scene may go on
        if ext.release_holder then pcall(ext.release_holder) end
    elseif ask and t - ask.t > 20 then
        -- (mod55) it won't: the screen and the controls back, next to the partner, whose game has the scene and
        -- goes on; the story follows from their steps
        cut.asked, cut.own = nil, false
        ext.dbg("scene %d given up", ask.id)
        -- (only when it left us held or in the dark: a small event that isn't a cutscene never shows as playing)
        local fm = sdk.get_managed_singleton("app.FadeManager")
        local okf, dark = pcall(function() return fm:call("isFadeOut", 4) end)
        if ext.scene_rescue and ((okf and dark == true) or ext.player_busy()) then pcall(ext.scene_rescue) end
    end
    if id == nil or cut.run_id ~= id then
        if cut.run_id then
            ext.dbg("scene %d ended here after %.0f s", cut.run_id, t - cut.run_t)
            if cut.copied and cut.copied[cut.run_id] then
                cut.copy_done = cut.copy_done or {}
                cut.copy_done[cut.run_id] = t
            end
        end
        cut.run_id, cut.run_t, cut.run_try, cut.forced = id, t, 0, nil
        return
    end
    if t - cut.run_t < 60 or cut.run_try >= 3 or not cfg.skip_together or not world_shared() then return end
    local shared = (cut.partner_play and cut.partner_play[id]) or (cut.sent_at and cut.sent_at[id])
    if shared == nil or cut.run_t - shared > 60 then return end
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and p.cut_len and math.abs(p.cut_began - cut.run_t) < 60 and t - cut.run_t > p.cut_len + 45 then
            cut.run_try = cut.run_try + 1
            cut.stuck_t = t + 5
            local ok, done = false, false
            if m:call("get_IsSkippable") then
                cut.replaying = true
                ok, done = pcall(m.call, m, "skip(System.Object)", m)
                cut.replaying = false
            end
            if ok and done then
                cut.fade_check = t + 8
                if ext.fade_arm then ext.fade_arm() end
                say("this cutscene ended for your partner a while ago and not here: skipped it")
            elseif cut.run_try == 3 then
                -- (mod48) last resort: the partner's waiting steps are let in, one of them may end it
                cut.forced = id
                if ext.fresh then ext.fresh.stuck_till = t + 60 end
                say("a cutscene doesn't end here and can't be skipped: the HOST goes to the main menu and loads the last save")
            end
            return
        end
    end
end

-- inside the game's GUI update
ext.cut_gui = function()
    local t = now()
    pcall(cut.watch_stuck, t)
    local mr = cut.mirror
    -- (mod55) the partner's steps that lead to this scene are still being taken here one by one: our own story
    -- starts it then. The copy came first, and our story asked for the same scene again on a black screen.
    if mr and t >= mr.at and not mr.gathered and t - mr.sent < 12 and story.steps and (next(story.steps.q) or #story.wait > 0) then
        mr.at = t + 1
    end
    -- (mod23) far from the partner (30 m): we're brought next to them first, then it plays here too (the
    -- scene's area is loaded there). Before, it didn't play here at all and the story went on without
    -- us. Not while down, dead or in a scene of our own; "Cutscenes: come to my partner" in the menu.
    if mr and t >= mr.at and not mr.gathered and cfg.cut_gather2 ~= false and mr.pos and me.go
        and not me.down and not me.dead and t - mr.sent < 10 then
        local far = true
        pcall(function()
            local my = me.go:call("get_Transform"):call("get_Position")
            far = (mr.pos - my):length() >= 30
        end)
        local m0 = mediator()
        local busy_here = (m0 and m0:call("get_IsPlayingCutScene")) or (ext.player_busy and ext.player_busy())
        if far and not busy_here then
            mr.gathered = true
            if ext.warp_to(mr.pos, mr.rot) then
                mr.at = t + 2.0 -- the area around us loads, then the scene
                say("your partner's cutscene: bringing you to them")
                return
            end
        end
    end
    -- (mod33) a partner's scene we were too far for plays here when we get to where it played (20 m),
    -- once, within 15 minutes: the one who arrived first saw it and the others never did
    if cut.later and t >= (cut.later_t or 0) then
        cut.later_t = t + 1
        local m1 = mediator()
        -- (mod46) only an interaction of our own holds it. The partner's story step can lock our controls
        -- until this very scene has played: it waited for the lock and the lock for it, for good.
        local locked = ext.player_busy and ext.player_busy()
        local own = locked and t - (ext.own_interact_t or -100) < 60
        local calm = me.go and m1 and not m1:call("get_IsPlayingCutScene") and not me.down and not me.dead
            and not own and (ext.settled == nil or ext.settled())
        cut.locked_since = locked and not own and not ext.scene_chain() and (cut.locked_since or t) or nil
        for id, lt in pairs(cut.later) do
            if lt.chapter ~= me.chapter or t - lt.sent > 900 or (cut.played[id] and cut.played[id] > lt.sent) then
                cut.later[id] = nil
            elseif calm and lt.pos then
                local okd, d = pcall(function() return (lt.pos - me.go:call("get_Transform"):call("get_Position")):length() end)
                if okd and d < 20 then
                    cut.later[id] = nil
                    cut.mirroring = true
                    local ok = pcall(M_PLAY.call, M_PLAY, m1, lt.id, lt.n, lt.label, lt.b, nil, nil)
                    cut.mirroring = false
                    if ok then
                        cut.copied = cut.copied or {}
                        cut.copied[lt.id] = t
                        say("playing the cutscene your partner saw here")
                    end
                    break
                elseif okd and not lt.fetched and cut.locked_since and t - cut.locked_since > 5 then
                    -- (mod46) locked by the story and too far to walk there: brought to where it plays, once
                    lt.fetched = true
                    ext.dbg("scene %d waits %.0f m away and our controls are locked: going there", id, d)
                    if ext.warp_to(lt.pos, lt.rot) then
                        say("your controls wait for your partner's cutscene: bringing you to it")
                    end
                    break
                end
            end
        end
    end
    if mr and t >= mr.at then
        cut.mirror = nil
        local m = mediator()
        local mine = cut.played[mr.id]
        -- (modified build) only with the partner near us (30 m): far ahead, their scene's area and actors
        -- weren't set up in this game and the event ran on missing objects
        local near = false
        pcall(function()
            local p = peers[mr.from]
            local s = p and p.snaps and p.snaps[#p.snaps]
            local my = me.go:call("get_Transform"):call("get_Position")
            near = s ~= nil and s.pos ~= nil and (s.pos - my):length() < 30
        end)
        -- (mod24) after a gather: only once our game has settled where it put us (the area loaded)
        if mr.gathered and ext.settled and not ext.settled() and t - mr.sent < 20 then
            cut.mirror, mr.at = mr, t + 0.5
            return
        end
        if not near and mr.pos and not (mine and t - mine < cut.REPLAY_WINDOW) then
            cut.later = cut.later or {}
            cut.later[mr.id] = { id = mr.id, n = mr.n, label = mr.label, b = mr.b, pos = mr.pos, rot = mr.rot, sent = mr.sent, chapter = me.chapter }
        end
        -- (mod39) near, and another scene still playing here (back-to-back scenes, ours a few seconds behind):
        -- it waits for it (up to 3 minutes) instead of being dropped for good
        if m and me.go and near and m:call("get_IsPlayingCutScene") and current_event(m) ~= mr.id
            and not (mine and t - mine < cut.REPLAY_WINDOW) and t - mr.sent < 180 then
            mr.waited = true
            cut.mirror, mr.at = mr, t + 0.5
            return
        end
        if m and me.go and near and t - mr.at < 12 and t - mr.sent < (mr.waited and 185 or 20) and not (mine and t - mine < cut.REPLAY_WINDOW) and current_event(m) ~= mr.id
            and not m:call("get_IsPlayingCutScene") then
            cut.mirroring = true
            local ok = pcall(M_PLAY.call, M_PLAY, m, mr.id, mr.n, mr.label, mr.b, nil, nil)
            cut.mirroring = false
            if ok then
                cut.copied = cut.copied or {}
                cut.copied[mr.id] = t
                cut.stats.mirrored = (cut.stats.mirrored or 0) + 1
                say("playing the cutscene your partner sees")
            end
        end
    end
    local dup = cut.dup_skip
    if dup then
        local m = mediator()
        if t > dup.till then
            cut.dup_skip = nil
        elseif m and m:call("get_IsPlayingCutScene") and m:call("get_IsSkippable") and current_event(m) == dup.id then
            cut.dup_skip, cut.replaying = nil, true
            local ok, done = pcall(m.call, m, "skip(System.Object)", m)
            cut.replaying = false
            if ok and done then
                cut.stats.dup_skipped, cut.fade_check = (cut.stats.dup_skipped or 0) + 1, t + 8
                if ext.fade_arm then ext.fade_arm() end
                say("skipped a cutscene you've already seen with your partner")
            end
        end
    end
    if cut.pending then
        local m = mediator()
        if t > cut.until_t then
            cut.pending = nil
        elseif m and m:call("get_IsPlayingCutScene") and m:call("get_IsSkippable") and current_event(m) == cut.pending then
            cut.pending, cut.replaying = nil, true
            local ok, done = pcall(m.call, m, "skip(System.Object)", m) -- the caller can't be null
            cut.replaying = false
            if ok and done then
                cut.stats.applied, cut.fade_check = cut.stats.applied + 1, t + 8
                if ext.fade_arm then ext.fade_arm() end
                say("your partner skipped the cutscene")
            end
        end
    end
    -- backstop: the cutscene layer's fade comes back once no cutscene plays (the game does it itself)
    if cut.fade_check and t > cut.fade_check then
        cut.fade_check = nil
        local m, fm = mediator(), sdk.get_managed_singleton("app.FadeManager")
        if ext.scene_chain and ext.scene_chain() then
            cut.fade_check = t + 2 -- (mod51)
        elseif fm and m and me.go and not m:call("get_IsPlayingCutScene") and fm:call("isFadeOut", 4) then
            pcall(fm.call, fm, "requestFadeIn", 4, 0.5, nil, nil)
        end
    end
end
end

-------------------------------------------------------------------------------------------------
-- after a game over
-------------------------------------------------------------------------------------------------
-- A game over sends a player back to a checkpoint, behind the partner. When our game has loaded (a
-- retry, a save) it tells the partner; a partner who stayed in this chapter all along answers so and
-- sends its world again, as to a player who joins: story steps (only forward), gimmicks, the item
-- box, recipes and the pickups it made here. A lobby owner whose own game just loaded waits 4 s for
-- that answer before it sends its world, so it never winds a partner who stayed back.
do
local STAYED = 1
local FROM_TITLE = 2 -- (mod46) loaded from the main menu (a save, a restarted game), not a game over's retry
local sync = { partner_stayed = false, resync_to = nil, stats = { resyncs = 0 } }
ext.sync = sync

-- may we send `pid` our whole world now?
ext.may_full_sync = function(st_net, pid)
    if sync.resync_to == pid then return true end
    if not (st_net and st_net.is_host) or sync.partner_stayed then return false end
    return now() >= (me.loaded_at or -100) + 4
end

ext.sync_scene = function()
    sync.partner_stayed, sync.resync_to = false, nil
end

-- someone we sent our world to left, or starts afresh (a co-op playthrough): when they're back in this
-- chapter they get the whole world again (story, gimmicks, box, recipes, our pickups here), as on a
-- first join. (A rejoining guest got nothing: the owner still had them down as synced.)
ext.on_peer_left = function(id)
    -- (mod43) a partner who left and came back gets the full sync again (left set, it blocked every one
    -- for the rest of the scene: no story, gimmicks or box for the rejoined guest)
    sync.partner_stayed = false
    if gim.full_done_for == id then gim.full_done_for = nil end
    if gim.full_synced then gim.full_synced[id] = nil end
    if story.full_done_for == id then story.full_done_for = nil end
    if story.full_synced then story.full_synced[id] = nil end
    if story.agains then story.agains[id] = nil end
    if box.full_done_for == id then box.full_done_for = nil end
    if box.full_synced then box.full_synced[id] = nil end
    if ext.recipes and ext.recipes.synced then ext.recipes.synced[id] = nil end
    if ext.recipes and ext.recipes.peer == id then ext.recipes.peer = nil end
    if sync.resync_to == id then sync.resync_to = nil end
    if foes.dead_sent_peers then foes.dead_sent_peers[id] = nil end
    if foes.presence then foes.presence[id] = nil end
    if foes.skel_sent then foes.skel_sent[id] = nil end
    sync.pickups_sent = sync.pickups_sent or {}
    sync.pickups_sent[id] = nil
end

-- our pickups in this chapter, once to a partner who gets our whole world
ext.send_pickups = function(to)
    sync.pickups_sent = sync.pickups_sent or {}
    if sync.pickups_sent[to] == me.chapter then return 0 end
    sync.pickups_sent[to] = me.chapter
    world.refresh(now())
    local n, sent = 0, {}
    for id in pairs(world.taken) do
        send_ctrl(string.pack("<Bs1s1", MSG_ITEM_TAKEN, me.chapter, id), to)
        sent[id], n = true, n + 1
    end
    if not cfg.pickups_for_both then
        for id, core in pairs(world.items) do
            if not sent[id] and not world.PERSONAL[world.item_category(core) or ""] then
                local ctx = core:get_field("_Context")
                local ss = core:get_field("_SpawnStatus")
                if ctx and not ctx:call("get_IsSpawn")
                    and ((ss and (ss:get_field("_SpawnLapTime") or 0) > 0) or core:get_field("_VanishHasAcquired") == true) then
                    send_ctrl(string.pack("<Bs1s1", MSG_ITEM_TAKEN, me.chapter, id), to)
                    n = n + 1
                end
            end
        end
    end
    return n
end

-- (mod52) The host loads (a save from the menu or in play, a retry): each guest is told once it's loaded, and
-- until a guest is in the new world nothing of its old one is taken. A guest that asked for the world after the
-- load isn't told: it has the new one (told up to a minute late, it was sent back to the menu again).
local AFTER_DEATH = 3
sync.old, sync.told = {}, {}
ext.host_loads = function()
    local st = session.status
    if not (st and st.is_host) then return end
    local t = now()
    local dead = (ext.life and ext.life.dead) == true
    if sync.host_load == nil or t - sync.host_load.t > 5 then sync.host_load = { t = t, dead = dead } end
    sync.told = {}
    for _, m in ipairs(st.members or {}) do
        if m.id ~= st.me then sync.old[m.id] = t + (dead and 40 or 90) end
    end
    if ext.fresh then ext.fresh.packed, ext.fresh.outs, ext.fresh.sent = nil, {}, {} end -- the world before
end
ext.old_world = function(id)
    local till = sync.old[id]
    if till == nil then return false end
    if now() < till then return true end
    sync.old[id] = nil
    return false
end
-- the host sends `id` its world as it is now
ext.world_served = function(id) sync.old[id], sync.told[id] = nil, true end
sync.tell = function(t_now)
    local hl, st = sync.host_load, session.status
    if hl == nil or me.go == nil or (me.loaded_at or 0) < hl.t then return end
    me.announce_load, ext.from_title = nil, nil -- instead of the plain word below
    if not (st and st.is_host) or t_now - me.loaded_at > 60 then sync.host_load = nil return end
    if t_now < (hl.next or 0) then return end
    hl.next = t_now + 1
    for _, m in ipairs(st.members or {}) do
        if m.id ~= st.me and not sync.told[m.id] and m.conn_state == 3 then -- 3: connected
            sync.told[m.id] = true
            send_ctrl(string.pack("<Bs1B", MSG.LOADED, me.chapter, hl.dead and AFTER_DEATH or FROM_TITLE), m.id)
        end
    end
end
-- The guest: the host has loaded. True when there's nothing more to do here. (mod67) It isn't sent to the main menu
-- to join again any more (each death of the host threw the guest out): it stays where it is and the two worlds
-- are put together, forward only (loaded_ctrl). Going to the host's save from the menu is up to the guest (F9).
sync.host_loaded = function(flag)
    local fr = ext.fresh
    if fr == nil or not cfg.fresh_join then return true end
    if fr.phase == "await_world" then
        fr.parts, fr.world_ready, fr.ask_t = nil, false, 0 -- the one on its way is the old one
        return true
    end
    if not fr.active then return true end
    if flag == AFTER_DEATH and (me.go == nil or me.dead or now() - (me.loaded_at or -100) < 30) then
        return true -- we died too: the same checkpoint loads here
    end
    if flag ~= AFTER_DEATH then ext.f9_till = now() + 60 end
    return false
end
-- (mod67) the host: a guest that stayed in while we loaded is sending its whole world; its story counts then
ext.story_accept = function(id) return now() < ((sync.accept or {})[id] or 0) end

ext.loaded_ctrl = function(from, _, data)
    local st_n = session.status
    local owner = st_n and not st_n.is_host and from == st_n.owner
    if owner then
        local _, _, fl = string.unpack("<Bs1B", data)
        if fl ~= STAYED and sync.host_loaded(fl) then return end
    elseif st_n and st_n.is_host and sync.old[from] and sync.host_load and sync.host_load.dead then
        sync.old[from] = nil -- we both died, and it has loaded
    end
    if not world_shared() then return end
    local _, chapter, flag = string.unpack("<Bs1B", data)
    if chapter ~= me.chapter or me.go == nil then return end
    if flag == STAYED then
        if st_n and st_n.is_host then -- (mod67) 60 s: its steps are sent again after 15 and 45 s
            sync.old[from] = nil
            sync.accept = sync.accept or {}
            sync.accept[from] = now() + 60
            say("your partner stayed in the game: taking what they had done")
        end
        sync.partner_stayed = true
        return
    end
    -- (mod39) the partner loaded: our dead list and who runs what again (its lists were cleared)
    if foes.dead_sent_peers then foes.dead_sent_peers[from] = nil end
    foes.next_full_owners = 0
    if now() - (me.loaded_at or -100) < 10 then return end -- we've just loaded too
    sync.resync_to = from
    sync.stats.resyncs = sync.stats.resyncs + 1
    if gim.full_synced then gim.full_synced[from] = nil end
    if story.full_synced then story.full_synced[from] = nil end
    if story.agains then story.agains[from] = nil end
    if box.full_synced then box.full_synced[from] = nil end
    if ext.recipes and ext.recipes.synced then ext.recipes.synced[from] = nil end
    send_ctrl(string.pack("<Bs1B", MSG.LOADED, me.chapter, STAYED), from)
    if sync.pickups_sent then sync.pickups_sent[from] = nil end
    local n = ext.send_pickups(from)
    say("your partner is back at a checkpoint: sending them this chapter as it is here (%d pickups)", n)
end

-- tell the partners once our game has loaded (up to 10 s, until someone is there)
ext.sync_late = function(t_now)
    sync.tell(t_now)
    if me.announce_load == nil or me.go == nil then return end
    -- (mod46) a minute more after the main menu: the partner's connection may come back later than our load
    if t_now > me.announce_load + (ext.from_title and 50 or 0) then
        me.announce_load, ext.from_title = nil, nil
        return
    end
    local p = partner_to_follow and partner_to_follow()
    if not world_shared() or p == nil or p.id == LOOPBACK_ID then return end
    me.announce_load = nil
    send_ctrl(string.pack("<Bs1B", MSG.LOADED, me.chapter, ext.from_title and FROM_TITLE or 0))
    ext.from_title = nil
end
end

-------------------------------------------------------------------------------------------------
-- where the partner is
-------------------------------------------------------------------------------------------------
-- On the game's map (app.UI2500GuiBehavior; open while its GameObject draws): a dot and the name
-- where the partner is, placed from our own icon's GUI position by the offset between us in the
-- world: the floor maps are 20.48 map units (GUI pixels at zoom 1) per metre, x to the right and z
-- down. Over 2.5 m up or down is another floor: the label says which. In play: when the partner's
-- puppet isn't in view, their name and distance where they are, or at the screen's edge toward them.
do
local MAP_SCALE, FLOOR_STEP = 20.48, 2.5
local T_MAP = sdk.typeof("app.UI2500GuiBehavior")
local mark = { map = nil, map_t = 0 }
ext.mark = mark

local function screen_size()
    local ok, s = pcall(imgui.get_display_size)
    if ok and s and s.x > 0 then return s.x, s.y end
    return 1920, 1080
end

local function find_map(t)
    if mark.map == nil and t > mark.map_t then
        mark.map_t = t + 3
        mark.map = world.scene_components(T_MAP)[1]
    end
    return mark.map
end

local function floor_tag(dy)
    if dy > FLOOR_STEP then return " (above)" end
    if dy < -FLOOR_STEP then return " (below)" end
    return ""
end

-- true when the map is open (whether or not the partner could be shown on it)
local function draw_on_map(m, p, ppos, mpos, sw, sh)
    if not m:call("get_GameObject"):call("get_DrawSelf") then return false end
    if m:get_field("_IsWorldMapMode") then return true end
    local g = m:get_field("_PlayerIconControl"):call("get_GlobalPosition")
    local zoom = m:get_field("_ZoomMagnification") or 1
    local d = ppos - mpos
    local x, y = g.x + d.x * MAP_SCALE * zoom, g.y + d.z * MAP_SCALE * zoom
    -- kept inside the map's frame (a rect around its centre)
    local okr, r = pcall(m.get_field, m, "_DisplayRange")
    if okr and r then
        local c, size = r:call("get_GlobalPosition"), r:call("get_Size")
        local hw, hh = size.w / 2 - 14, size.h / 2 - 24
        x, y = math.max(c.x - hw, math.min(c.x + hw, x)), math.max(c.y - hh, math.min(c.y + hh, y))
    end
    x, y = x * sw / 1920, y * sh / 1080
    draw.filled_circle(x, y, 9, 0xFF30A0FF, 16)
    draw.outline_circle(x, y, 10, 0xFF000000, 16)
    local label = p.name .. floor_tag(d.y)
    draw.text(label, x - #label * 3.5, y + 12, 0xFF30A0FF)
    return true
end

local function draw_edge(p, ppos, mpos, sw, sh, why)
    local dist = (ppos - mpos):length()
    local label = string.format("%s  %d m%s%s", p.name, math.floor(dist + 0.5), floor_tag(ppos.y - mpos.y), why)
    local sp = draw.world_to_screen(ppos + Vector3f.new(0, 1.0, 0))
    if sp and sp.x > 40 and sp.x < sw - 40 and sp.y > 40 and sp.y < sh - 40 then
        draw.text(label, sp.x - #label * 3.5, sp.y, 0xC0FFFFFF)
        return
    end
    local cam = sdk.get_primary_camera():call("get_GameObject"):call("get_Transform")
    local rot = cam:call("get_Rotation")
    local d = ppos - cam:call("get_Position")
    local a = math.atan(d:dot(rot * Vector3f.new(1, 0, 0)), d:dot(rot * Vector3f.new(0, 0, -1)))
    local x = sw / 2 + math.sin(a) * (sw / 2 - 90)
    local y = sh / 2 - math.cos(a) * (sh / 2 - 50)
    draw.filled_circle(x, y, 7, 0xFF30A0FF, 12)
    draw.text(label, math.max(4, math.min(sw - #label * 7 - 4, x - #label * 3.5)), y + 10, 0xFF30A0FF)
end

ext.mark_draw = function()
    if not cfg.partner_marker or me.go == nil then return end
    local t = now()
    local sw, sh = screen_size()
    local mpos = me.go:call("get_Transform"):call("get_Position")
    local m = find_map(t)
    for _, p in pairs(peers) do
        local s = p.snaps[#p.snaps]
        if s and p.chapter == me.chapter and t - p.last < 3 then
            -- where the puppet stands (the self test's echo is placed off our own position)
            local pup = p.puppet
            local ready = pup and pup.state == "ready" and pup.root
            local ppos = ready and pup.root:call("get_Transform"):call("get_Position") or s.pos
            local open = false
            if m then
                local okm, o = pcall(draw_on_map, m, p, ppos, mpos, sw, sh)
                if okm then open = o else mark.map = nil end
            end
            local in_view = ready and pup.visible and (ppos - mpos):length() < 25
            if not open and not in_view then
                local cutscene = p.flags and p.flags & FLAG_CUTSCENE ~= 0
                pcall(draw_edge, p, ppos, mpos, sw, sh, cutscene and "  (cutscene)" or "")
            end
        end
    end
end

ext.mark_scene = function()
    mark.map, mark.map_t = nil, 0
end
end

-------------------------------------------------------------------------------------------------
-- enemy drops
-------------------------------------------------------------------------------------------------
-- What an enemy leaves when it dies (ItemManager.requestGenerateItem with ReliefCh, made in the game
-- of the player who runs that enemy) is made in the partner's game too, at the same spot; the
-- partner's copy of the enemy drops nothing of its own (its IsPermitedItemDropnOnDead is cleared
-- before it dies there). Picking one up takes the partner's copy away, unless each player picks up
-- their own: generated items have per-PC IDs, so they're matched by item and place (1.5 m). The
-- amount data is a copy of one of our own stocks (PanelState.deployAmountData) given the item and
-- count: app.ItemAmountData can't be created from Lua.
do
local SIG_GEN = "requestGenerateItem(app.ItemAmountData, via.Position, via.Quaternion, app.ItemGenerateRequestType, System.Action`1<app.ItemContext>, System.Action`1<app.ItemCore>)"
local T_ITEM_CORE = sdk.typeof("app.ItemCore")
local drops = { applying = false, relief = nil, stats = { sent = 0, made = 0, taken = 0 } }
ext.drops = drops

local function relief()
    if drops.relief == nil then
        drops.relief = sdk.find_type_definition("app.ItemGenerateRequestType"):get_field("ReliefCh"):get_data(nil) or false
    end
    return drops.relief or nil
end

local function is_relief(obj_or_addr)
    local r = relief()
    if r == nil or obj_or_addr == nil then return false end
    local a = type(obj_or_addr) == "number" and obj_or_addr or obj_or_addr:get_address()
    return a == r:get_address()
end

local function share()
    return cfg.share_drops and world_shared()
end

sdk.hook(sdk.find_type_definition("app.ItemManager"):get_method(SIG_GEN), function(args)
    if drops.applying or not share() or not is_relief(sdk.to_int64(args[6])) then return end
    local a = sdk.to_managed_object(args[3])
    local okp, pos = pcall(sdk.to_valuetype, args[4], "via.Position")
    if a == nil or not okp or pos == nil then return end
    local item = a:get_field("_ItemID")
    -- (mod36) an app.ItemID object, not a string: its name (nothing was ever sent before)
    if type(item) ~= "string" then
        local okn, nm = pcall(function() return item:get_field("_Name") end)
        if not okn or type(nm) ~= "string" then okn, nm = pcall(function() return item:call("ToString") end) end
        item = (okn and type(nm) == "string") and nm or nil
    end
    local okc, count = pcall(a.get_field, a, "_Stock")
    if type(item) ~= "string" then return end
    send_ctrl(string.pack("<Bs1s1i4ddd", MSG.DROP, me.chapter, item, okc and count or 1,
        pos:get_field("x"), pos:get_field("y"), pos:get_field("z")))
    drops.stats.sent = drops.stats.sent + 1
end, nil)

sdk.hook(sdk.find_type_definition("app.ItemCore"):get_method("notifyPickupped(System.Boolean)"), function(args)
    if drops.applying or not share() or (sdk.to_int64(args[3]) & 1) == 0 then return end
    local core = sdk.to_managed_object(args[2])
    local ok, gt = pcall(core.get_field, core, "_GenerateType")
    if not ok or not is_relief(gt) then return end
    local name = core:call("get_ItemID"):get_field("_Name")
    local p = core:call("get_GameObject"):call("get_Transform"):call("get_Position")
    -- (mod36) each picks up their own copy of an enemy drop, but a gift is taken from both floors
    if cfg.pickups_for_both then
        local gift = false
        for i = #(drops.gifts or {}), 1, -1 do
            local g = drops.gifts[i]
            if now() - g.t > 1800 then
                table.remove(drops.gifts, i)
            elseif g.item == name and (Vector3f.new(g.x, g.y, g.z) - p):length() < 2.0 then
                table.remove(drops.gifts, i)
                gift = true
                break
            end
        end
        if not gift then return end
    end
    send_ctrl(string.pack("<Bs1s1ddd", MSG.DROP_TAKEN, me.chapter, name, p.x, p.y, p.z))
end, nil)

-- an ItemAmountData to fill in: a copy of the first stock in our hands
local function amount_data()
    local m = sdk.get_managed_singleton("app.InventoryManager")
    local d = m and m:get_field("_Inventories")
    local n = d and d:get_field("_count") or 0
    for i, e in ipairs(elements(d and d:get_field("_entries")) or {}) do
        if i > n then break end
        local inv = (e:get_field("hashCode") or -1) >= 0 and e:get_field("value") or nil
        local k = inv and inv:get_field("_InventoryKey")
        if k and k:get_field("_BoardType") == 0 and not k:get_field("_IsTemporal") then
            -- (mod39) an item stock (the first panel is often a gun: its data made no item - the gift the
            -- partner dropped and we never saw), kept alive while the game uses it
            for _, st in ipairs(elements(inv:call("getPanelStates")) or {}) do
                local oka, a = pcall(st.call, st, "deployAmountData")
                if oka and a and a:get_type_definition():get_full_name() == "app.ItemStockData" then return a:add_ref() end
            end
        end
    end
    return nil
end

local function make_drop(item, count, x, y, z)
    local f = sdk.find_type_definition("app.ItemID"):get_field(item)
    local id = f and f:get_data(nil)
    local a = id and amount_data()
    if a == nil then
        if id then say("couldn't make %s here (no item stock in your hands to copy)", tostring(item)) end -- (mod39)
        return
    end
    a:call("set_ItemID", id)
    pcall(a.set_field, a, "_Stock", count)
    local pos = ValueType.new(sdk.find_type_definition("via.Position"))
    pos:set_field("x", x)
    pos:set_field("y", y)
    pos:set_field("z", z)
    local im = sdk.get_managed_singleton("app.ItemManager")
    drops.applying = true
    local ok = pcall(im.call, im, SIG_GEN, a, pos, Quaternion.new(1, 0, 0, 0), relief(), nil, nil)
    drops.applying = false
    if ok then drops.stats.made = drops.stats.made + 1 end
end

-- Giving the partner something: a stack from our hands put on the floor at our feet as a drop (made
-- in the partner's game too, see above), for them to pick up; anywhere, not only at an item box.
-- Stocks of these kinds only: a gun would lose what it has loaded, and key items and files belong to
-- the story of the one who has them.
local SIG_REMOVE_HAND = "removePanel(app.Inventory.PanelKey, app.ItemStockChangedEventType)"
local GIVE_KINDS = { Heal = true, Ammo = true, Material = true, SubWeapon = true }
local give = { names = {}, kinds = {} }
ext.give = give

-- (mod13) recover a key item lost to a dropped connection: every key item in the catalog with its name in
-- the game's language (read once, inside the GUI update), and one put into our hands on request
ext.key_list = nil
ext.load_key_list = function()
    local out = {}
    local msg_get = sdk.find_type_definition("via.gui.message"):get_method("get(System.Guid)")
    local d = sdk.get_managed_singleton("app.ItemManager"):get_field("_ItemCatalog"):get_field("_Dict")
    local count = d:get_field("_count") or 0
    for i, e in ipairs(d:get_field("_entries"):get_elements()) do
        if i > count then break end
        if (e:get_field("hashCode") or -1) >= 0 then
            pcall(function()
                local det = e:get_field("value"):get_field("_Value")
                local c1 = det:get_field("_ItemCategory"):call("ToString")
                local okc2, c2 = pcall(function() return det:get_field("_ItemSortCategory"):call("ToString") end)
                if c1 == "KeyItem" or (okc2 and c2 == "KeyItem") then
                    local id = e:get_field("key"):call("ToString")
                    local okn, label = pcall(msg_get.call, msg_get, nil, det:get_field("_NameMessageId"))
                    label = (okn and type(label) == "string" and label ~= "") and label or id
                    out[#out + 1] = { id = id, label = label, low = (label .. " " .. id):lower() }
                end
            end)
        end
    end
    table.sort(out, function(a, b) return a.label < b.label end)
    ext.key_list = out
end
-- (mod14) where the real one lies in this world: picked up the game's way it also sets the story's flags
-- (one put in our hands doesn't, and a scene that waits for that pickup doesn't start)
ext.find_key = function(id)
    if me.go == nil then return end
    world.refresh(now())
    local mp = me.go:call("get_Transform"):call("get_Position")
    local found = 0
    for wid, core in pairs(world.items or {}) do
        pcall(function()
            local okn, name = pcall(function() return core:call("get_ItemID"):get_field("_Name") end)
            if not okn or name ~= id then return end
            local spawned = core:get_field("_Context"):call("get_IsSpawn")
            local okp, pos = pcall(function() return core:call("get_GameObject"):call("get_Transform"):call("get_Position") end)
            found = found + 1
            if okp and pos then
                say("%s (%s): %s, %.0f m from you (%.1f, %.1f, %.1f)", id, wid, spawned and "lying here" or "taken in this world",
                    (pos - mp):length(), pos.x, pos.y, pos.z)
            else
                say("%s (%s): %s", id, wid, spawned and "lying here" or "taken in this world")
            end
        end)
    end
    if found == 0 then say("%s isn't lying anywhere loaded here (go near where it was and try again)", id) end
    pcall(function()
        local names = {}
        for _, f in ipairs(sdk.find_type_definition("app.ItemStockChangedEventType"):get_fields()) do
            if f:is_static() then names[#names + 1] = f:get_name() end
        end
        log.info(TAG .. "ItemStockChangedEventType: " .. table.concat(names, ", "))
    end)
end

ext.give_key = function(id)
    if me.go == nil then return end
    -- (mod14) dropped at our feet, for us to pick up the game's way: its pickup sets what the story waits
    -- for (one put straight in our hands opened the door but the scene after it never started)
    local p = me.go:call("get_Transform"):call("get_Position")
    local n0 = drops.stats.made
    make_drop(id, 1, p.x, p.y + 0.1, p.z)
    if drops.stats.made > n0 then
        say("%s is on the floor at your feet: pick it up", id)
    else
        say("couldn't drop %s here", id)
    end
end

-- the item's name in the game's language and its category (from the item catalog), kept
local function item_info(id_name)
    local n = give.names[id_name]
    if n then return n, give.kinds[id_name] end
    local ok, s, kind = pcall(function()
        local d = sdk.get_managed_singleton("app.ItemManager"):get_field("_ItemCatalog"):get_field("_Dict")
        local count = d:get_field("_count")
        for i, e in ipairs(d:get_field("_entries"):get_elements()) do
            if i > count then break end
            if (e:get_field("hashCode") or -1) >= 0 and e:get_field("key"):call("ToString") == id_name then
                local det = e:get_field("value"):get_field("_Value")
                local c = det:get_field("_ItemCategory")
                local okc, cs = pcall(c.call, c, "ToString")
                return sdk.find_type_definition("via.gui.message"):get_method("get(System.Guid)"):call(nil, det:get_field("_NameMessageId")),
                    okc and cs or ""
            end
        end
    end)
    n = (ok and type(s) == "string" and s ~= "") and s or id_name
    give.names[id_name], give.kinds[id_name] = n, ok and kind or ""
    return n, give.kinds[id_name]
end

-- the stocks in our character's hands: { {inv, key, item, count, name}, ... }
give.items = function()
    local user = ({ cp_A100 = "User00", cp_A000 = "User01" })[me.kind]
    if me.go then
        local ok_u, eq_u = pcall(function()
            local eq = me.go:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment"))
            local inv = eq and eq:get_field("_Inventory")
            local k = inv and inv:get_field("_InventoryKey")
            return k and k:get_field("_User"):call("ToString")
        end)
        if ok_u and type(eq_u) == "string" and eq_u ~= "" then user = eq_u end
    end
    local m = sdk.get_managed_singleton("app.InventoryManager")
    local d = m and m:get_field("_Inventories")
    local n = d and d:get_field("_count") or 0
    local out = {}
    for i, e in ipairs(elements(d and d:get_field("_entries")) or {}) do
        if i > n then break end
        local inv = (e:get_field("hashCode") or -1) >= 0 and e:get_field("value") or nil
        local k = inv and inv:get_field("_InventoryKey")
        local u = k and k:get_field("_User")
        local okn, uname = pcall(function() return u:call("ToString") end)
        if k and k:get_field("_BoardType") == 0 and not k:get_field("_IsTemporal") and okn and (user == nil or uname == user) then
            for _, st in ipairs(elements(inv:call("getPanelStates")) or {}) do
                local a = st:call("deployAmountData")
                if a and a:get_type_definition():get_full_name() == "app.ItemStockData" then
                    local item = st:get_field("<ItemID>k__BackingField"):call("ToString")
                    local name, kind = item_info(item)
                    if GIVE_KINDS[kind] then
                        out[#out + 1] = { inv = inv, key = st:get_field("<Key>k__BackingField"), item = item,
                            count = st:get_field("<Stock>k__BackingField") or 0, name = name }
                    end
                end
            end
        end
    end
    return out
end

-- inside the game's GUI update: the drop first, then the stack out of our hands
give.drop = function(e)
    ext.later(function()
        local a = nil
        for _, st in ipairs(elements(e.inv:call("getPanelStates")) or {}) do
            if st:get_field("<ItemID>k__BackingField"):call("ToString") == e.item then
                local okd, x = pcall(st.call, st, "deployAmountData")
                if okd and x then a, e.key = x:add_ref(), st:get_field("<Key>k__BackingField") break end
            end
        end
        if a == nil or me.go == nil then say("couldn't drop %s", e.name) return end
        local tr = me.go:call("get_Transform")
        local p = tr:call("get_Position")
        local f = tr:call("get_Rotation") * Vector3f.new(0, 0, 1)
        local pos = ValueType.new(sdk.find_type_definition("via.Position"))
        pos:set_field("x", p.x + f.x * 0.8)
        pos:set_field("y", p.y + 0.1)
        pos:set_field("z", p.z + f.z * 0.8)
        local im = sdk.get_managed_singleton("app.ItemManager")
        drops.applying = true -- (mod36) sent below, as a gift
        local okg = pcall(im.call, im, SIG_GEN, a, pos, Quaternion.new(1, 0, 0, 0), relief(), nil, nil)
        drops.applying = false
        if not okg then
            say("couldn't drop %s", e.name)
            return
        end
        -- (mod36) the partner's game makes it too: the drop hook read the item's id as a string and it
        -- isn't one, so nothing was sent and only the giver saw it. A negative count marks a gift: whoever
        -- picks it up takes it from both floors (each one's own copy is for enemy drops only).
        local gx, gy, gz = p.x + f.x * 0.8, p.y + 0.1, p.z + f.z * 0.8
        send_ctrl(string.pack("<Bs1s1i4ddd", MSG.DROP, me.chapter, e.item, -math.max(1, e.count or 1), gx, gy, gz))
        drops.stats.sent = drops.stats.sent + 1
        drops.gifts = drops.gifts or {}
        drops.gifts[#drops.gifts + 1] = { item = e.item, x = gx, y = gy, z = gz, t = now() }
        local moved = sdk.find_type_definition("app.ItemStockChangedEventType"):get_field("Moved"):get_data(nil)
        pcall(e.inv.call, e.inv, SIG_REMOVE_HAND, e.key, moved)
        say("dropped %s x%d for your partner", e.name, e.count)
    end)
end

give.drop_item_by_id = function(id_str)
    if id_str == nil or id_str == "" then return false end
    local ok, items = pcall(give.items)
    if not ok then return false end
    for _, e in ipairs(items) do
        if e.item == id_str and (e.count or 0) > 0 then
            give.drop(e)
            return true
        end
    end
    return false
end

-- In-game inventory context menu integration ("Give to partner" right inside app.UI2200GuiContextMenu)
;(function()
    local CMD_GIVE = 15 -- Sell (unused in normal in-game inventory board)
    local T_CM = sdk.find_type_definition("app.UI2200GuiContextMenu")
    if not T_CM then return end
    local ctx_menu, ctx_item, pending_menu = nil, nil, nil

    local m_open = T_CM:get_method("open(app.UI2200GuiContextMenu.OpenParam)")
    if m_open then
        sdk.hook(m_open, function(args)
            ctx_menu, ctx_item = nil, nil
            local has_peer = next(peers) ~= nil or (session and session.status and session.status.state == "in_lobby")
            if not has_peer then return end
            local self = sdk.to_managed_object(args[2])
            local param = sdk.to_managed_object(args[3])
            if not (self and param) then return end
            local okm, mode = pcall(param.call, param, "get_mode")
            local oki, item_id = pcall(param.call, param, "get_ItemId")
            local id_str = oki and item_id and item_id:call("ToString")
            local kind = id_str and select(2, item_info(id_str)) or nil
            -- (mod35) why "Give to partner" isn't offered, once per item (the log says what to fix)
            ext.give_why = ext.give_why or {}
            local why_key = tostring(id_str) .. "|" .. tostring(mode)
            if not ext.give_why[why_key] then
                ext.give_why[why_key] = true
                log.info(TAG .. string.format("give menu: item %s kind %s mode %s -> %s", tostring(id_str), tostring(kind), tostring(mode),
                    (not okm or mode ~= 0) and "not the inventory's own menu" or (not GIVE_KINDS[kind] and "kind not giveable" or "offered")))
            end
            if not okm or mode ~= 0 then return end
            if not id_str then return end
            if not GIVE_KINDS[kind] then return end
            local okc, list_obj = pcall(param.call, param, "get_CommandTypeList")
            local cur = okc and list_obj and elements(list_obj) or nil
            if not cur then return end
            for _, c in ipairs(cur) do
                if pcall(c.call, c, "get_CommandType") and c:call("get_CommandType") == CMD_GIVE then
                    ctx_menu, ctx_item = self, id_str
                    return
                end
            end
            local new_arr = sdk.create_managed_array("app.GuiInventoryContextMenuCommand", #cur + 1):add_ref()
            for i, c in ipairs(cur) do new_arr[i - 1] = c:add_ref() end -- (modified build) the old list held their only refs
            local cmd = sdk.create_instance("app.GuiInventoryContextMenuCommand"):add_ref()
            cmd:call("set_CommandType", CMD_GIVE)
            cmd:call("set_CanExecute", true)
            new_arr[#cur] = cmd
            param:call("set_CommandTypeList", new_arr)
            ctx_menu, ctx_item = self, id_str
        end, nil)
    end

    local m_setup = T_CM:get_method("setupCommandListGui(app.GuiInventoryContextMenuCommand[], System.Int32, System.Int32, System.Int32)")
    if m_setup then
        sdk.hook(m_setup, function(args)
            pending_menu = sdk.to_managed_object(args[2])
        end, function(retval)
            local m = pending_menu
            pending_menu = nil
            if m and ctx_item then
                pcall(function()
                    local cmds = m:get_field("_CurrentCommandTypeList")
                    local guis = m:get_field("_CommandItemGui")
                    if cmds and guis then
                        local c_arr, g_arr = cmds:get_elements(), guis:get_elements()
                        for i, c in ipairs(c_arr) do
                            if c:call("get_CommandType") == CMD_GIVE and g_arr[i] then
                                g_arr[i]:call("setVisible", true)
                                g_arr[i]:call("setStateDefault")
                                g_arr[i]:call("setName(System.String)", "Give to partner")
                                break
                            end
                        end
                    end
                end)
            end
            return retval
        end)
    end

    local force_decidable = false
    local m_isdec = T_CM:get_method("isCommandDecidable(System.UInt32)")
    if m_isdec then
        sdk.hook(m_isdec, function(args)
            force_decidable = false
            local self = sdk.to_managed_object(args[2])
            if not (self and ctx_item) then return end
            local idx = sdk.to_int64(args[3]) & 0xFFFFFFFF
            local cmds = self:get_field("_CurrentCommandTypeList")
            local arr = cmds and cmds:get_elements()
            local c = arr and arr[idx + 1]
            if c and c:call("get_CommandType") == CMD_GIVE then force_decidable = true end
        end, function(retval)
            if force_decidable then force_decidable = false return sdk.to_ptr(1) end
            return retval
        end)
    end

    local function on_decide_pre(args)
        local self = sdk.to_managed_object(args[2])
        if not (self and ctx_item) then return end
        local idx = nil
        local param = args[3] and sdk.to_managed_object(args[3])
        if param then
            local ok, v = pcall(param.call, param, "get_selectIndex")
            if ok and v ~= nil then
                idx = v
            else
                local ok2, v2 = pcall(param.get_field, param, "<selectIndex>k__BackingField")
                if ok2 and v2 ~= nil then idx = v2 end
            end
        end
        if idx == nil then
            local slh = self:get_field("_GuiSimpleListHelper")
            local ok, v = pcall(slh.call, slh, "get_SelectItemIndex")
            if ok then idx = v end
        end
        if idx == nil then return end
        local cmds = self:get_field("_CurrentCommandTypeList")
        local arr = cmds and cmds:get_elements()
        local c = arr and arr[idx + 1]
        if c and c:call("get_CommandType") == CMD_GIVE then
            local item_id = ctx_item
            ctx_menu, ctx_item = nil, nil
            give.drop_item_by_id(item_id)
            pcall(self.call, self, "close")
            return sdk.PreHookResult.SKIP_ORIGINAL
        end
    end
    for _, sig in ipairs({
        "<setupSimpleListHelper>b__67_0(app.GuiSimpleListHelper.OnDecidedParam)",
        "onCommandDecided(app.GuiSimpleListHelper.OnDecidedParam)",
    }) do
        local md = T_CM:get_method(sig)
        if md then sdk.hook(md, on_decide_pre, nil) end
    end

    local m_close = T_CM:get_method("close")
    if m_close then
        sdk.hook(m_close, function()
            ctx_menu, ctx_item = nil, nil
        end, nil)
    end
end)()

local function take_drop(item, x, y, z)
    local at = Vector3f.new(x, y, z)
    for _, core in ipairs(world.scene_components(T_ITEM_CORE)) do
        local ok, gt = pcall(core.get_field, core, "_GenerateType")
        if ok and is_relief(gt) and core:call("get_ItemID"):get_field("_Name") == item then
            local p = core:call("get_GameObject"):call("get_Transform"):call("get_Position")
            local ctx = core:get_field("_Context")
            if (p - at):length() < 1.5 and ctx and ctx:call("get_IsSpawn") then
                drops.applying = true
                pcall(ctx.call, ctx, "set_IsSpawn", false)
                drops.applying = false
                drops.stats.taken = drops.stats.taken + 1
                return
            end
        end
    end
end

ext.drops_ctrl = function(from, kind, data)
    if not share() then return end
    if kind == MSG.DROP then
        local _, chapter, item, count, x, y, z = string.unpack("<Bs1s1i4ddd", data)
        if count < 0 then -- (mod36) a gift: taken from both floors when picked up
            count = -count
            drops.gifts = drops.gifts or {}
            drops.gifts[#drops.gifts + 1] = { item = item, x = x, y = y, z = z, t = now() }
            local p = peers[from]
            say("%s left you %s x%d on the floor", p and p.name or "your partner", item, count)
        end
        if chapter == me.chapter then ext.later(function() make_drop(item, count, x, y, z) end) end
    else
        local _, chapter, item, x, y, z = string.unpack("<Bs1s1ddd", data)
        if chapter == me.chapter then ext.later(function() take_drop(item, x, y, z) end) end
    end
end
end

-------------------------------------------------------------------------------------------------
-- the game's world as data
-------------------------------------------------------------------------------------------------
-- The save data objects the game's save handlers create (what a save holds: story flows, gimmicks, items
-- picked up, enemies, events seen...) to a plain table and back, so one game's world can be loaded by
-- another (see the co-op playthrough). Same game build on both sides.
-- Non-reference data (numbers, enums, structs without references) is copied as raw bytes (field offsets
-- from the type info; array elements from 0x20); strings and references are set through set_field so the
-- engine's reference counting stays right.
ext.worldx = (function()
local W = {}

local function skip_type_name(n)
    return n == "System.Type" or n == "System.RuntimeType" or n:find("Comparer", 1, true) or n:find("^via%.threading%.")
        or n:find("^System%.Action") or n:find("^System%.Func") or n:find("Delegate", 1, true) or n:find("EventHandler", 1, true)
        or n:find("^via%.GameObject") or n:find("^via%.Component") or n:find("^via%.Transform")
end

-- "A`2.Entry[[X, asm, ...],[Y, asm, ...]]" (an array's element name) -> "A`2.Entry<X,Y>"
local function normalize(name)
    local i, n = 1, #name
    local function parse_args()
        local args = {}
        i = i + 1 -- the outer "["
        while i <= n and name:sub(i, i) == "[" do
            i = i + 1
            local parts, start = {}, i
            while i <= n do
                local c = name:sub(i, i)
                if c == "[" and name:sub(i + 1, i + 1) == "[" then
                    parts[#parts + 1] = name:sub(start, i - 1)
                    parts[#parts + 1] = parse_args()
                    start = i
                elseif c == "]" then
                    parts[#parts + 1] = name:sub(start, i - 1)
                    i = i + 1
                    break
                else
                    i = i + 1
                end
            end
            local a = table.concat(parts):gsub(",%s*[%w%.]+,%s*Version=[^,%]]*,%s*Culture=[^,%]]*,%s*PublicKeyToken=%w+", "")
            args[#args + 1] = (a:gsub("^%s+", ""):gsub("%s+$", ""))
            if name:sub(i, i) == "," then i = i + 1 end
        end
        i = i + 1 -- the outer "]"
        return "<" .. table.concat(args, ",") .. ">"
    end
    local out = {}
    while i <= n do
        if name:sub(i, i + 1) == "[[" then
            out[#out + 1] = parse_args()
        else
            out[#out + 1] = name:sub(i, i)
            i = i + 1
        end
    end
    return table.concat(out)
end
W.normalize = normalize

local PRIM = { ["System.Boolean"] = true, ["System.Byte"] = true, ["System.SByte"] = true, ["System.Int16"] = true,
    ["System.UInt16"] = true, ["System.Int32"] = true, ["System.UInt32"] = true, ["System.Int64"] = true,
    ["System.UInt64"] = true, ["System.Single"] = true, ["System.Double"] = true, ["System.Char"] = true,
    ["System.IntPtr"] = true, ["System.UIntPtr"] = true }

local blit_cache = {}
local function blittable(td)
    local n = td:get_full_name()
    local b = blit_cache[n]
    if b ~= nil then return b end
    blit_cache[n] = true
    b = true
    for _, f in ipairs(td:get_fields()) do
        if not f:is_static() then
            local ft = f:get_type()
            if not (PRIM[ft:get_full_name()] or ft:is_enum() or (ft:is_value_type() and blittable(ft))) then b = false break end
        end
    end
    blit_cache[n] = b
    return b
end

-- "p" raw bytes (numbers, enums, structs without references), "s" string, "v" struct with references, "r" reference
local function kind_of(ft)
    local fn = ft:get_full_name()
    if PRIM[fn] or ft:is_enum() then return "p" end
    if fn == "System.String" then return "s" end
    if ft:is_value_type() then return blittable(ft) and "p" or "v" end
    return "r"
end
W.kind_of = kind_of

local size_cache = {}
local function vsize(td)
    local n = td:get_full_name()
    local s = size_cache[n]
    if s == nil then
        s = td:get_valuetype_size()
        size_cache[n] = s
    end
    return s
end

local HEX = {}
for b = 0, 255 do HEX[b] = string.format("%02x", b) end

-- raw bytes of `o` at [off, off + size) as hex
local function read_hex(o, off, size)
    local t = {}
    local i = 0
    while i + 8 <= size do
        local s = string.pack("<i8", o:read_qword(off + i))
        for k = 1, 8 do t[#t + 1] = HEX[s:byte(k)] end
        i = i + 8
    end
    while i < size do
        t[#t + 1] = HEX[o:read_byte(off + i) & 0xFF]
        i = i + 1
    end
    return table.concat(t)
end
local function write_hex(o, off, hex)
    local size = #hex // 2
    local i = 0
    while i + 8 <= size do
        local s = hex:sub(i * 2 + 1, i * 2 + 16):gsub("..", function(h) return string.char(tonumber(h, 16)) end)
        o:write_qword(off + i, (string.unpack("<i8", s)))
        i = i + 8
    end
    while i < size do
        o:write_byte(off + i, tonumber(hex:sub(i * 2 + 1, i * 2 + 2), 16))
        i = i + 1
    end
end
W.read_hex, W.write_hex = read_hex, write_hex

local ARRAY_DATA = 0x20

-- classes used as named constants (static fields holding instances of the class itself, like
-- GameDifficultyID.ID0030): such an object is sent by the static's name and is that same static on
-- the other side (a copy would be another object: lookups by identity would miss it)
local statics_cache = {}
local function static_names(td)
    local n = td:get_full_name()
    local m = statics_cache[n]
    if m then return m end
    m = {}
    local t = td
    while t and t:get_full_name() ~= "System.Object" do
        for _, f in ipairs(t:get_fields()) do
            if f:is_static() and f:get_type():get_full_name() == n then
                local ok, v = pcall(f.get_data, f, nil)
                if ok and type(v) == "userdata" then m[v:get_address()] = f:get_name() end
            end
        end
        t = t:get_parent_type()
    end
    statics_cache[n] = m
    return m
end

function W.encode(roots)
    local types, type_idx = {}, {}
    local descs = {}  -- type index -> { {name, kind, field type index, offset}, ... }
    local nodes, node_of = {}, {}
    local function tidx(td)
        local n = td:get_full_name()
        local i = type_idx[n]
        if i then return i end
        types[#types + 1] = n
        i = #types
        type_idx[n] = i
        return i
    end
    -- instance fields (base types first); offsets from the object start (objects) or the data (structs)
    local function desc(td, is_struct)
        local i = tidx(td)
        if descs[i] then return descs[i], i end
        local d = {}
        descs[i] = d
        local chain, t = {}, td
        while t and t:get_full_name() ~= "System.Object" and t:get_full_name() ~= "System.ValueType" do
            chain[#chain + 1] = t
            t = t:get_parent_type()
        end
        for c = #chain, 1, -1 do
            for _, f in ipairs(chain[c]:get_fields()) do
                if not f:is_static() then
                    local ft = f:get_type()
                    if not skip_type_name(ft:get_full_name()) then
                        local off = is_struct and f:get_offset_from_fieldptr() or f:get_offset_from_base()
                        d[#d + 1] = { f:get_name(), kind_of(ft), tidx(ft), off }
                    end
                end
            end
        end
        return d, i
    end
    local enc_obj
    local function tdi(i) return sdk.find_type_definition(normalize(types[i])) end
    -- a struct with references: `src` is a ValueType (data at 0) or a boxed struct (data at 0x10)
    local function enc_struct(src, base, std)
        local d = desc(std, true)
        local out = {}
        for k, fd in ipairs(d) do
            local kind = fd[2]
            if kind == "p" then
                out[k] = read_hex(src, base + fd[4], vsize(tdi(fd[3])))
            else
                local okf, v = pcall(src.get_field, src, fd[1])
                if not okf or v == nil then out[k] = false
                elseif kind == "v" then out[k] = enc_struct(v, 0, tdi(fd[3]))
                elseif kind == "s" then out[k] = type(v) == "userdata" and v:call("ToString") or tostring(v)
                else out[k] = type(v) == "userdata" and enc_obj(v) or false end
            end
        end
        return out
    end
    enc_obj = function(o)
        local addr = o:get_address()
        if node_of[addr] then return node_of[addr] end
        local td = o:get_type_definition()
        local tn = td:get_full_name()
        if skip_type_name(tn) then return false end
        local node = {}
        nodes[#nodes + 1] = node
        local id = #nodes
        node_of[addr] = id
        node[1] = tidx(td)
        if not td:is_value_type() and tn:sub(-2) ~= "[]" then
            local sn = static_names(td)[addr]
            if sn then
                node[2], node[3] = "S", sn
                return id
            end
        end
        if tn:sub(-2) == "[]" then
            local etd = sdk.find_type_definition(normalize(tn:sub(1, -3)))
            local len = o:call("get_Length")
            if etd == nil then node[2] = "a?" return id end
            local ek = kind_of(etd)
            node[2], node[3], node[4], node[5] = "a", ek, tidx(etd), len
            if ek == "p" then
                node[6] = read_hex(o, ARRAY_DATA, len * vsize(etd))
            elseif ek == "v" then
                local items = {}
                for i = 0, len - 1 do
                    local okv, b = pcall(o.call, o, "GetValue(System.Int32)", i)
                    items[i + 1] = (okv and b) and enc_struct(b, 0x10, etd) or false
                end
                node[6] = items
            else
                local items = {}
                for i = 0, len - 1 do
                    local okv, v = pcall(o.call, o, "GetValue(System.Int32)", i)
                    if not okv or v == nil then items[i + 1] = false
                    elseif ek == "s" then items[i + 1] = v:call("ToString")
                    else items[i + 1] = enc_obj(v) end
                end
                node[6] = items
            end
            return id
        end
        local d = desc(td, false)
        local vals = {}
        for k, fd in ipairs(d) do
            local kind = fd[2]
            if kind == "p" then
                vals[k] = read_hex(o, fd[4], vsize(tdi(fd[3])))
            elseif kind == "v" then
                local okf, v = pcall(o.get_field, o, fd[1])
                vals[k] = (okf and v) and enc_struct(v, 0, tdi(fd[3])) or false
            else
                local okf, v = pcall(o.get_field, o, fd[1])
                if not okf or v == nil then vals[k] = false
                elseif kind == "s" then vals[k] = type(v) == "userdata" and v:call("ToString") or tostring(v)
                else vals[k] = type(v) == "userdata" and enc_obj(v) or false end
            end
        end
        node[2] = vals
        return id
    end
    local root_ids = {}
    for key, obj in pairs(roots) do root_ids[key] = enc_obj(obj) end
    local dl = {}
    for i, d in pairs(descs) do dl[#dl + 1] = { i, d } end
    return { v = 2, types = types, descs = dl, nodes = nodes, roots = root_ids }
end

function W.decode(data)
    local types = data.types
    local descs = {}
    for _, e in ipairs(data.descs) do descs[e[1]] = e[2] end
    local tds = {}
    local function td_of(i)
        local t = tds[i]
        if t == nil then
            t = sdk.find_type_definition(normalize(types[i])) or false
            tds[i] = t
        end
        return t or nil
    end
    local objs, missing = {}, {}
    for id, node in ipairs(data.nodes) do
        if node[2] == "a" then
            local arr = sdk.create_managed_array(normalize(types[node[4]]), node[5])
            if arr then objs[id] = arr:add_ref() else missing[#missing + 1] = types[node[1]] end
        elseif node[2] == "S" then
            local td = td_of(node[1])
            local f = td and td:get_field(node[3])
            local ok, v = pcall(function() return f:get_data(nil) end)
            if ok and v then objs[id] = v else missing[#missing + 1] = types[node[1]] .. "." .. tostring(node[3]) end
        elseif node[2] ~= "a?" then
            local o = sdk.create_instance(normalize(types[node[1]]))
            if o then objs[id] = o:add_ref() else missing[#missing + 1] = types[node[1]] end
        end
    end
    -- an array field that was null on the host's side comes as an empty array (as a save the game
    -- loads itself does): a new game's B800 backup had SpawnBanInfos null, and CharacterManager's
    -- restore threw on it again and again (the guest's load never ended)
    -- Strings written into the game's objects are held for good, one per text: the game keeps them
    -- (a character's ids, names) and a string Lua freed later crashed it when it compared them
    -- (String.Equals in LockOnTargetDriver's scan, minutes after the world loaded: v0.16.1 logs).
    W.strs = W.strs or {}
    local function perm_string(v)
        local s = W.strs[v]
        if s == nil then
            local ok, ms = pcall(sdk.create_managed_string, v)
            s = ok and ms and ms:add_ref_permanent() or false
            W.strs[v] = s
        end
        return s or nil
    end
    local empty_cache = {}
    local function empty_array(ti)
        local n = normalize(types[ti] or "")
        if n:sub(-2) ~= "[]" then return nil end
        local a = empty_cache[n]
        if a == nil then
            local ok, arr = pcall(sdk.create_managed_array, n:sub(1, -3), 0)
            a = ok and arr and arr:add_ref() or false
            empty_cache[n] = a
        end
        return a or nil
    end
    -- a struct with references as a ValueType
    local function build_struct(ti, vals)
        local std = td_of(ti)
        local vt = ValueType.new(std)
        local d = descs[ti] or {}
        for k, fd in ipairs(d) do
            local v = vals[k]
            if fd[2] == "p" then
                if v then write_hex(vt, fd[4], v) end
            elseif fd[2] == "v" then
                if v then pcall(vt.set_field, vt, fd[1], build_struct(fd[3], v)) end
            elseif fd[2] == "s" then
                if v then pcall(vt.set_field, vt, fd[1], perm_string(v)) end
            else
                local x = v and objs[v] or empty_array(fd[3])
                if x then pcall(vt.set_field, vt, fd[1], x) end
            end
        end
        return vt
    end
    for id, node in ipairs(data.nodes) do
        local o = objs[id]
        if o and node[2] ~= "S" then
            if node[2] == "a" then
                local ek, eti, len, items = node[3], node[4], node[5], node[6]
                if ek == "p" then
                    if len > 0 then write_hex(o, ARRAY_DATA, items) end
                elseif ek == "v" then
                    for i = 0, len - 1 do
                        if items[i + 1] then
                            local vt = build_struct(eti, items[i + 1])
                            pcall(function() o[i] = vt end)
                        end
                    end
                else
                    for i = 0, len - 1 do
                        local v = items[i + 1]
                        if v then
                            local x = ek == "s" and perm_string(v) or objs[v]
                            if x then pcall(function() o[i] = x end) end
                        end
                    end
                end
            else
                local d = descs[node[1]] or {}
                local vals = node[2]
                for k, fd in ipairs(d) do
                    local v = vals[k]
                    if fd[2] == "p" then
                        if v then write_hex(o, fd[4], v) end
                    elseif fd[2] == "v" then
                        if v then pcall(o.set_field, o, fd[1], build_struct(fd[3], v)) end
                    elseif fd[2] == "s" then
                        pcall(o.set_field, o, fd[1], v and perm_string(v) or nil)
                    else
                        -- (mod10: back to the original) mod5 left a field the host had but this game couldn't
                        -- make as the constructor made it: the game's load then stopped at the first restored
                        -- handler (MainGameFlowManager) and the guest never got into the host's world
                        pcall(o.set_field, o, fd[1], (v and objs[v]) or empty_array(fd[3]))
                    end
                end
            end
        end
    end
    local roots = {}
    for key, id in pairs(data.roots) do roots[key] = id and objs[id] or nil end
    return roots, missing, objs
end

return W
end)()

-------------------------------------------------------------------------------------------------
-- the guest's co-op playthrough
-------------------------------------------------------------------------------------------------
-- A guest who brings their own save into the host's world clashes with it: their story, chapter and
-- item box are their own (a guest from Chap4 jumped back into Chap3_02 got a black screen, and their
-- item box went into the host's). With "Join as a co-op playthrough" (on by default) the guest joins
-- from the main menu: their game starts a new game right in the host's chapter on the host's
-- difficulty (GameDifficultyManager.setNewGameDifficulty, TitleFlowController.onNewGame, then
-- MainGameFlowManager.setNewGameSceneName: onNewGame sets it back to Chap1_00; the scene loads after
-- the fade), and the host's world comes in as on any join (story, locks, puzzles, item box, recipes).
-- While it lasts the guest's game saves nothing into game slots (save requests are skipped; the
-- system slot with settings and achievements still saves), so their own saves are never touched.
-- What the guest carries (both characters' hands: items, the ammo in guns, money, the pouch level,
-- equipped weapons and shortcuts) is kept by the mod in re9coop_coop_<host's Steam ID>.json, written
-- when the host's game saves, every 2 minutes and when the guest leaves, and put back the next time
-- they join that host; the first time they get a copy of what the host carries. A guest who joins
-- while playing their own save is asked to go to the main menu first; until then nothing of the two
-- worlds is shared.
-- The host's world: the host's game also sends its whole world as save data (every save handler's
-- createGameSlotSavedata, through ext.worldx, ~0.7 MB in 60 KB pieces): what a save of it would hold
-- now (story, gimmicks, items taken, enemies, events seen, the chapter and the spot it's at), but not
-- the inventories (the guest's own things are put in their hands, the box is the host's through the box
-- sync), achievements or the flashlight settings. A guest with a save of their own loads it ("Continue")
-- while every handler's restoreGameSlotSavedata gets the host's data instead: their game comes up in
-- the host's world, at the host's spot, as if it were their save (their save file is only read). A
-- guest without a save gets the new game in the host's chapter. The host sends its world again each
-- time it saves; a load in the co-op playthrough (a game over, "Restart") loads the host's last world
-- the same way.
-- (a function of its own: the main chunk is at Lua's limit of 200 locals)
;(function()
local T_TITLE = sdk.typeof("app.TitleFlowController")
local T_DIFFICULTY = sdk.find_type_definition("app.GameDifficultyID")
local T_EQUIP = sdk.find_type_definition("app.InventoryEquipSlot")
local T_SHORTCUT = sdk.find_type_definition("app.InventoryShortcutSlot")
local EQUIP = { "Primary", "Secondary" }
local SHORTCUTS = { "Equip_Up", "Equip_Up2", "Equip_Down", "Equip_Down2", "Equip_Left", "Equip_Left2", "Equip_Right", "Equip_Right2" }
local PLAY_START, PLAY_KIT, PLAY_WORLD, PLAY_PIECES = 1, 2, 3, 4 -- (mod50) PIECES: only those that didn't come
-- not taken from the host's world: inventories (the guest's own things), achievements, flashlight settings
local WORLD_KEEP = { InventoryManager = true, AchievementManager = true, LayeredParamManager = true }
local WORLD_CHUNK = 16384
local CAT_SYSTEM = 1 -- app.SaveSlotCategory.System
local title_controller -- below
local fresh = {
    active = false,     -- in a co-op playthrough: our game slots don't save
    phase = nil,        -- "asked" (the host's chapter), "starting", "arrived", "await_kit", "playing"
    host = nil, chapter = nil, t = 0, title_t = 0, title = false, saved_t = 0,
    fade_since = nil, fade_t = 0,
    world = nil,        -- the host's world, decoded: save handler key -> save data object
    world_on = false,   -- the save handlers' restores get the host's world
    world_tag = 0, out = nil, parts = nil, subs = 0, via = nil,
}
ext.fresh = fresh

-- the game's save handlers: key -> handler object
local function save_handlers()
    local ssm = sdk.get_managed_singleton("app.SaveServiceManager")
    local d = ssm and ssm:get_field("_GameSlotSaveHandlers")
    local n = d and d:get_field("_count") or 0
    local out = {}
    for i, e in ipairs(elements(d and d:get_field("_entries")) or {}) do
        if i > n then break end
        if (e:get_field("hashCode") or -1) >= 0 then out[e:get_field("key")] = e:get_field("value"):get_field("_Handler") end
    end
    return out
end

-- our world as the save handlers would save it now, encoded (inside the game's GUI update)
local function world_blob()
    local roots = {}
    for key, h in pairs(save_handlers()) do
        if not WORLD_KEEP[key] then
            local args = sdk.create_instance("app.GameSlotSaveEventArgs")
            local m = h:get_type_definition():get_method("app.IGameSlotSaveHandler.createGameSlotSavedata(app.GameSlotSaveEventArgs)")
            if args and m then
                args:call("set_KeyName", key)
                local ok, data = pcall(m.call, m, h, args)
                if ok and data then roots[key] = data end
            end
        end
    end
    return json.dump_string(ext.worldx.encode(roots))
end

-- send our world to `to` (compressed, queued per recipient so 4-player joins never overwrite each other)
-- (mod50) max_age: a joining partner's request takes the world packed at most that many seconds ago (asked
-- twice, it was packed twice), and one on its way to them already isn't started over
local function send_world(to, max_age)
    ext.later(function()
        fresh.outs, fresh.sent = fresh.outs or {}, fresh.sent or {}
        if max_age then
            for _, o in ipairs(fresh.outs) do
                if o.to == to and now() - o.t0 < 20 then return end
            end
        end
        local c = fresh.packed
        if not (max_age and c and c.chapter == me.chapter and now() - c.t <= max_age) then
            local ok, raw = pcall(world_blob)
            if not ok then say("couldn't pack the world: %s", tostring(raw)) return end
            local comp = net and net.compress and net.compress(raw) or nil
            local blob = comp and ("\1" .. comp) or ("\0" .. raw)
            fresh.world_tag = (fresh.world_tag % 60000) + 1
            local chunks = {}
            for i = 1, #blob, WORLD_CHUNK do chunks[#chunks + 1] = blob:sub(i, i + WORLD_CHUNK - 1) end
            c = { tag = fresh.world_tag, chunks = chunks, size = #blob, t = now(), chapter = me.chapter }
            fresh.packed = c
            say("packing world for partner: %d KB -> %d KB (%d pieces)", #raw // 1024, #blob // 1024, #chunks)
        end
        for i = #fresh.outs, 1, -1 do
            if fresh.outs[i].to == to then table.remove(fresh.outs, i) end
        end
        fresh.sent[to] = c
        fresh.outs[#fresh.outs + 1] = { to = to, tag = c.tag, chunks = c.chunks, next = 1, size = c.size, t0 = now(), next_t = 0 }
    end)
end
-- (mod50) the pieces a partner says it lacks; false when it asks about a world we no longer have
local function send_pieces(to, tag, list)
    local c = (fresh.sent or {})[to]
    if c == nil or c.tag ~= tag then return false end
    fresh.outs = fresh.outs or {}
    for _, o in ipairs(fresh.outs) do
        if o.to == to then return true end -- still going out
    end
    fresh.outs[#fresh.outs + 1] = { to = to, tag = tag, chunks = c.chunks, order = list, next = 1, size = c.size, t0 = now(), next_t = 0 }
    return true
end
ext.fresh_send_world = send_world

local function peer_conn_state(id)
    local st = session.status
    for _, m in ipairs((st and st.members) or {}) do
        if m.id == id then return m.conn_state or 0 end
    end
    return 0
end

local function pump_world()
    local outs = fresh.outs
    if outs == nil or #outs == 0 or net == nil then return end
    -- (mod42) the world waits while other messages wait to be sent again (it was what filled the queue)
    if #(ext.ctrl_retry or {}) > 0 then return end
    local t = now()
    for i = #outs, 1, -1 do
        local o = outs[i]
        if peers[o.to] == nil then
            table.remove(outs, i) -- (mod42) the partner left: not sent on to nobody
        elseif t >= (o.next_t or 0) then
            local cs = peer_conn_state(o.to)
            if not ((cs == 1 or cs == 2) and t - (o.t0 or t) < 15) then
                -- (mod50) a partner still at the menu or loading has nothing else coming: a piece every frame
                -- (0.4 s, was 1.5 s); one who plays keeps room for the rest
                local pr = peers[o.to]
                local joining = #pr.snaps == 0 or t - (pr.last or 0) > 3
                local idx = o.order and o.order[o.next] or (not o.order and o.next) or nil
                local c = idx and o.chunks[idx]
                if c == nil and o.order then
                    table.remove(outs, i)
                    say("sent %d missing piece(s) of your world again", #o.order)
                elseif c == nil then
                    table.remove(outs, i)
                    say("sent your world to your partner (%d KB, %d pieces%s)", o.size // 1024, #o.chunks,
                        (o.waits or 0) > 0 and string.format("; Steam's queue was full %d times", o.waits) or "")
                else
                    local n = net.send(string.pack("<BI2I2I2s4", MSG.WORLD, o.tag, idx, #o.chunks, c), true, CH_CTRL, o.to)
                    if (n or 0) <= 0 then o.waits = (o.waits or 0) + 1 o.next_t = t + (joining and 0.1 or 0.5) -- (mod42) backs off
                    else o.next = o.next + 1 o.next_t = joining and 0 or t + 0.06 end -- (mod42) ~270 KB/s, room for the rest
                end
            end
        end
    end
end

-- does this game have a real game/auto save to load ("Continue")? (ignoring System settings slots)
local T_SAVE_CAT = sdk.find_type_definition("app.SaveSlotCategory")
local function has_own_save()
    local ssm = sdk.get_managed_singleton("app.SaveServiceManager")
    if ssm == nil then return false end
    for _, cname in ipairs({ "Auto", "Game" }) do
        local cat = T_SAVE_CAT and T_SAVE_CAT:get_field(cname)
        local cv = cat and pcall(cat.get_data, cat, nil) and cat:get_data(nil)
        if cv then
            local ok, used = pcall(ssm.call, ssm, "isUsedSaveSlotFromAll(app.SaveSlotCategory)", cv)
            if ok and used == true then return true end
        end
    end
    return false
end

-- every save handler's restore takes the host's world instead while fresh.world_on (hooked once the
-- handlers exist)
local function hook_restores()
    if fresh.restores_hooked then return end
    local hs = save_handlers()
    if next(hs) == nil then return end
    fresh.restores_hooked = true
    for key, h in pairs(hs) do
        local m = h:get_type_definition():get_method("app.IGameSlotSaveHandler.restoreGameSlotSavedata(app.SavedataObjectBase, app.GameSlotRestoreEventArgs)")
        if m and not WORLD_KEEP[key] then
            sdk.hook(m, function(args)
                local sub = fresh.world_on and fresh.world and fresh.world[key]
                -- a handler the game restores again and again (until it says it's done) never takes
                -- the host's data: CharacterManager with a world from another chapter (the host's new
                -- game, our save in Chap3_02) was asked every frame and the load never ended. After
                -- 20 tries in one load it gets our own (the rest of the world stays the host's).
                if sub and fresh.restore_n then
                    local n = (fresh.restore_n[key] or 0) + 1
                    fresh.restore_n[key] = n
                    if n > 20 then
                        sub = nil
                        if n == 21 then
                            fresh.own_keys = fresh.own_keys or {}
                            fresh.own_keys[#fresh.own_keys + 1] = key
                        end
                    end
                end
                if sub then
                    args[3] = sdk.to_ptr(sub)
                    fresh.subs = fresh.subs + 1
                end
                -- which handlers restored what, in order (said when the load ends or gives up)
                if fresh.world_on and fresh.restored and #fresh.restored < 80 then
                    fresh.restored[#fresh.restored + 1] = key .. (sub and "" or "(own)")
                end
            end, nil)
        end
    end
end

-- at the main menu: "Continue" with the host's world in place of ours (GUI update)
local function start_world_load()
    if ext.lobby_close then ext.lobby_close(true) end
    local tfc = title_controller()
    if tfc == nil or fresh.world == nil then return false end
    hook_restores()
    fresh.world_on, fresh.subs, fresh.via, fresh.load_go = true, 0, "world", me.go_addr
    fresh.restored, fresh.restore_n, fresh.own_keys = {}, {}, nil
    fresh.continue_t, fresh.continue_n = nil, 0
    tfc:call("onContinue")
    return true
end

title_controller = function(any_phase)
    local sm = sdk.get_native_singleton("via.SceneManager")
    local scene = sm and sdk.call_native_func(sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
    local list = scene and scene:call("findComponents(System.Type)", T_TITLE)
    local all = elements(list)
    local tfc = all and all[1] or nil
    if tfc == nil then return nil end
    if not any_phase then
        local ok, ph = pcall(tfc.get_field, tfc, "_CurrPhase")
        if ok and ph ~= nil and ph ~= 7 then return nil end -- 7 = UpdateTitleMenu (menu ready)
    end
    return tfc
end
ext._has_own_save = has_own_save
ext.has_own_save = has_own_save
ext.title_controller = title_controller

ext.fresh_return_to_title = function()
    if me.go == nil then return false end
    fresh.phase, fresh.asked_again, fresh.hold_logged, fresh.wait_menu_logged = nil, nil, nil, nil
    ext.later(function()
        local u = sdk.create_instance("app.GuiPauseMenuController.Unit", true)
        if u then
            u:add_ref()
            pcall(u.call, u, ".ctor")
            pcall(u.call, u, "returnToTitle")
        end
    end)
    say("returning to the main menu to join the host fresh...")
    return true
end

local function guest_session()
    if _G.re9coop_test_guest then return _G.re9coop_test_guest end -- dev bridge only
    local st = session.status
    if st == nil or st.state ~= "in_lobby" or st.is_host or not st.owner or st.owner == "" or st.owner == st.me then return nil end
    return st
end

-- the guest plays their own save in someone's lobby: nothing is shared until they're in the
-- co-op playthrough
ext.fresh_hold = function()
    return cfg.fresh_join and not fresh.active and guest_session() ~= nil
end

local function static_of(t, name)
    local f = t and t:get_field(name)
    local ok, v = pcall(function() return f and f:get_data(nil) end)
    return ok and v or nil
end

-- our hands, one inventory per character (board type 0)
local function hand_inventories()
    local m = sdk.get_managed_singleton("app.InventoryManager")
    local d = m and m:get_field("_Inventories")
    local n = d and d:get_field("_count") or 0
    local out = {}
    for i, e in ipairs(elements(d and d:get_field("_entries")) or {}) do
        if i > n then break end
        local inv = (e:get_field("hashCode") or -1) >= 0 and e:get_field("value") or nil
        local k = inv and inv:get_field("_InventoryKey")
        local u = k and k:get_field("_User")
        if k and u and k:get_field("_BoardType") == 0 and not k:get_field("_IsTemporal") then
            local ok, name = pcall(u.call, u, "ToString")
            if ok and name then out[name] = inv end
        end
    end
    return out
end

local function position_of(st)
    local p = st and st:call("get_Position")
    return p and (p.x .. "," .. p.y) or nil
end

-- what we carry, for both characters
local function read_kit()
    local kit = {}
    for user, inv in pairs(hand_inventories()) do
        local u = { level = inv:call("get_Level"), money = inv:call("get_Moneys"), panels = {}, equip = {}, shortcuts = {} }
        for _, st in ipairs(elements(inv:call("getPanelStates")) or {}) do
            local e = box.panel_entry(st)
            if e then u.panels[#u.panels + 1] = e end
        end
        for _, s in ipairs(EQUIP) do
            local ok, st = pcall(inv.call, inv, "getEquipPanelState", static_of(T_EQUIP, s), false)
            u.equip[s] = ok and position_of(st) or nil
        end
        for _, s in ipairs(SHORTCUTS) do
            local ok, st = pcall(inv.call, inv, "getShortcutPanelState", static_of(T_SHORTCUT, s), false)
            u.shortcuts[s] = ok and position_of(st) or nil
        end
        kit[user] = u
    end
    return kit
end

-- Weapons in our hands with no weapon object behind them can't be equipped (v0.16.1: Leon in the
-- hospital after his things were put back). Every weapon panel gets its weapon the way the game maps
-- it (ItemUtil.tryGetWeaponID: it10_02_000 -> arm0400) and PlayerEquipment.addWeapon makes the missing
-- ones (checked on the stand: removeAllWeapon, then this, gave all three back and one equipped).
-- Inside the game's GUI update.
ext.sync_weapons = function()
    if me.go == nil then return 0 end
    local eq = me.go:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment"))
    local inv = eq and eq:get_field("_Inventory")
    if inv == nil then return 0 end
    ext.m_wid = ext.m_wid or sdk.find_type_definition("app.ItemUtil"):get_method("tryGetWeaponID(app.ItemID, app.WeaponID)")
    ext.wid_buf = ext.wid_buf or ValueType.new(sdk.find_type_definition("System.UInt64"))
    local have = {}
    for _, w in ipairs(elements(eq:call("getWeapons")) or {}) do
        local ok, wid = pcall(w.call, w, "get_WeaponID")
        if ok and wid then have[wid:call("ToString")] = true end
    end
    local n = 0
    for _, st in ipairs(elements(inv:call("getPanelStates")) or {}) do
        local id = st:call("get_ItemID")
        local buf = ext.wid_buf
        buf:write_qword(0, 0)
        local ok, r = pcall(ext.m_wid.call, ext.m_wid, nil, id, buf:address())
        local p = buf:read_qword(0)
        local wid = ok and r and p ~= 0 and sdk.to_managed_object(p) or nil
        local name = wid and wid:call("ToString")
        if name and not have[name] then
            have[name] = true
            if pcall(eq.call, eq, "addWeapon(app.WeaponID, System.Action`1<app.Arms>)", wid, nil) then n = n + 1 end
        end
    end
    if n > 0 then say("%d weapon(s) in your hands had no weapon behind them: made", n) end
    return n
end

-- (mod69) The weapon wheel (and the scroll through it) shows only weapons with a shortcut slot. The game gives one on a
-- pickup; a weapon the mod put in the bag (the kit, the partner's, the story's) had none and couldn't be scrolled to.
-- Each weapon in hand without one gets a free slot, once: a slot the player empties stays empty (all: by hand).
-- A weapon still with no weapon object behind it 5 s later gets it too. Inside the game's GUI update.
local SLOT_ORDER = { "Equip_Up", "Equip_Right", "Equip_Down", "Equip_Left", "Equip_Up2", "Equip_Right2", "Equip_Down2", "Equip_Left2" }
ext.wheel_fix = function(all)
    if me.go == nil then return end
    local eq = me.go:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment"))
    local inv = eq and eq:get_field("_Inventory")
    if inv == nil then return end
    local user = ext.hand_user()
    local W = ext.wheel or { given = {} }
    ext.wheel = W
    local function slots() -- slot -> position of its panel, and back; nil: couldn't be read
        local by, of = {}, {}
        for _, n in ipairs(SLOT_ORDER) do
            local ok, st = pcall(inv.call, inv, "getShortcutPanelState", static_of(T_SHORTCUT, n), false)
            if not ok then return nil end
            local pos = position_of(st)
            if pos then by[n], of[pos] = pos, n end
        end
        return by, of
    end
    local by, of = slots()
    if by == nil then
        if not W.failed then W.failed = true ext.dbg("wheel: the slots can't be read") end
        return
    end
    local list, sig = {}, {}
    for _, st in ipairs(elements(inv:call("getPanelStates")) or {}) do
        local pos, id = position_of(st), st:call("get_ItemID")
        local name = id and id:get_field("_Name")
        if pos and name and fresh.cat_of(name) == "Weapon" then
            list[#list + 1] = { name = name, pos = pos, key = st:call("get_Key") }
            sig[#sig + 1] = name .. "=" .. (of[pos] or "none")
        end
    end
    sig = user .. ": " .. table.concat(sig, ", ")
    if sig ~= W.sig then W.sig = sig ext.dbg("wheel: %s", sig) end
    local n, full = 0, nil
    for _, x in ipairs(list) do
        local k = user .. " " .. x.name
        if of[x.pos] then
            W.given[k] = true
        elseif all or not W.given[k] then
            local done = false
            for _, slot in ipairs(SLOT_ORDER) do
                if by[slot] == nil then
                    local before = by
                    pcall(inv.call, inv, "setShortcut", x.key, static_of(T_SHORTCUT, slot), false)
                    by, of = slots()
                    if by == nil then return end
                    -- a big weapon may take two slots: one that had its own keeps it
                    local pushed = false
                    for s, pos in pairs(before) do
                        if of[pos] == nil then
                            pushed = true
                            for _, y in ipairs(list) do
                                if y.pos == pos then pcall(inv.call, inv, "setShortcut", y.key, static_of(T_SHORTCUT, s), false) end
                            end
                        end
                    end
                    if pushed then
                        by, of = slots()
                        if by == nil then return end
                    end
                    if of[x.pos] then
                        done, n = true, n + 1
                        ext.dbg("wheel: %s -> %s", x.name, of[x.pos])
                        break
                    end
                end
            end
            W.given[k] = true -- tried
            if not done then full = x.name end
        end
    end
    if n > 0 then say("%d weapon(s) had no place in the weapon wheel: added", n) end
    if full then say("no free place in the weapon wheel for %s: give it one in the inventory (Shortcut)", full) end
    if all and n == 0 and full == nil then say("weapon wheel: every weapon in your bag has its place") end
end
ext.wheel_tick = function(t)
    if fresh.title then ext.wheel = nil end -- another save may be loaded from there
    if t < (ext.wheel_t or 0) then return end
    ext.wheel_t = t + 5
    if me.go == nil or not world_shared() or t - (me.loaded_at or 0) < 10 or fresh.phase == "await_kit" then return end
    if (ext.settled and not ext.settled()) or in_cutscene() or me.down or me.dead then return end
    ext.try("weapon wheel error", ext.wheel_fix)
    -- what's in the bag changed (or we loaded): its weapon objects, once the game had its time to make them
    local sig = tostring(me.loaded_at) .. (ext.wheel and ext.wheel.sig or "")
    if sig ~= ext.wheel_seen then ext.wheel_seen, ext.wheel_check = sig, true
    elseif ext.wheel_check then ext.wheel_check = nil pcall(ext.sync_weapons) end
end

-- make our hands hold exactly that (inside the game's GUI update)
-- (mod58) names of what an inventory holds (and the item box with it)
fresh.names_in = function(inv, with_box)
    local out = {}
    local function add(i)
        local ok, l = pcall(box.read_box, i)
        for _, x in ipairs(ok and l or {}) do out[x.e:match("^[^|]*")] = true end
    end
    if inv then add(inv) end
    if with_box then
        for _, b in pairs(box.box_inventories()) do add(b) end
    end
    return out
end
local function apply_kit(kit)
    if ext.lift_item_bans then pcall(ext.lift_item_bans) end
    fresh.key_base = nil
    fresh.kit_ids = fresh.kit_ids or {}
    for _, u in pairs(kit) do
        for _, e in ipairs(type(u) == "table" and u.panels or {}) do
            local name = e:match("^[^|]*")
            if name then fresh.kit_ids[name] = true end
        end
    end
    local invs = hand_inventories()
    local n = 0
    for user, u in pairs(kit) do
        local inv = invs[user]
        if inv then
            local panels = u.panels or {}
            local cur_boxes = box.read_box(inv)
            if #panels == 0 and #cur_boxes > 0 then
                -- Don't let an earlier snapshot of an uninitialized character (e.g. User01 before Leon's Chap3_01 switch) wipe an initialized inventory
            else
                if u.level then pcall(inv.call, inv, "setLevel", u.level) end
                local money = inv:call("get_Moneys") or 0
                if u.money and u.money ~= money then pcall(inv.call, inv, "mergeMoneys", u.money - money) end
                for _, x in ipairs(cur_boxes) do box.remove_panel(inv, x.key) end
                for _, e in ipairs(panels) do
                    if box.add_entry(inv, e) then n = n + 1 else say("couldn't put %s in your hands", e:match("^[^|]*")) end
                end
                -- (mod58) our things are from when we last left: a weapon or key the host's world has since (given by
                -- the story in the meantime) was thrown away right here. Put back, unless it's in the item box.
                local have = fresh.names_in(inv, true)
                for _, x in ipairs(cur_boxes) do
                    local name = x.e:match("^[^|]*")
                    local cat = fresh.cat_of and fresh.cat_of(name)
                    if (cat == "Weapon" or cat == "KeyItem") and not have[name] then
                        have[name] = true
                        local put = box.add_entry(inv, x.e)
                        say(put and "kept %s from the host's world (you didn't have it)" or "no room for %s from the host's world", name)
                    end
                end
                local at = {}
                for _, st in ipairs(elements(inv:call("getPanelStates")) or {}) do
                    local pos = position_of(st)
                    if pos then at[pos] = st:call("get_Key") end
                end
                for _, s in ipairs(EQUIP) do
                    local pos = (u.equip or {})[s]
                    if pos and at[pos] then pcall(inv.call, inv, "setEquip", at[pos], static_of(T_EQUIP, s))
                    elseif not pos then pcall(inv.call, inv, "resetEquip", static_of(T_EQUIP, s)) end
                end
                for s, pos in pairs(u.shortcuts or {}) do
                    if at[pos] then pcall(inv.call, inv, "setShortcut", at[pos], static_of(T_SHORTCUT, s), false) end
                end
            end
        end
    end
    pcall(ext.sync_weapons)
    -- the key items we hold now are the count to keep (a grant right after this is a second copy)
    if fresh.key_panels then
        local ok, cur = pcall(fresh.key_panels)
        if ok then
            local base = {}
            for name, list in pairs(cur) do base[name] = #list end
            fresh.key_base = base
        end
    end
    fresh.kit_applied_t = now() -- (mod39) the key share takes its baseline again
    return n
end

-- (mod64) The log: the game's own story actions that hand out or take things and lights, as they run here. With them it
-- shows which of the two games ran one and which didn't. Only watched, nothing is changed.
for _, n in ipairs({ "AddItemAction", "RemoveItemAction", "AddSpecialWeaponAction", "TryTakeOverItemAction", "InventoryBackupAction",
    "InventoryMoveAction", "PlayerEquipAction", "PlayerLightUseRequestAction", "FlashLightSwitchAction", "SwitchPlayerAction" }) do
    pcall(function()
        local td = sdk.find_type_definition("app.LevelFlowBehaviorTreeAction_FSM_" .. n)
        for _, m in ipairs(td and td:get_methods() or {}) do -- its own only: the base's would be every action there is
            if m:get_name() == "start" and not m:is_static() then
                sdk.hook(m, function() pcall(ext.dbg, "story action: %s", n) end, nil)
            end
        end
    end)
end

-- A key item the game gives a second time: our things came back from the last co-op session (which
-- held, say, Grace's photo), and the host's story then got to where the game hands that item out
-- again. The guest got one more copy each time (5 photos in the hands after 5 new starts with the
-- same host on the stand, a full inventory). Key items that came with our things and now show up
-- once more, not picked up from the floor (world.picked_t) nor out of the item box (box.used_t), are
-- taken out again. Key items the kit didn't hold, or one we picked up, are ours to keep.
fresh.key_cats = {}

local function is_key_item(id)
    local name = id and id:get_field("_Name")
    if not name then return false, nil end
    local cat = fresh.key_cats[name]
    if cat == nil then
        local m = sdk.get_managed_singleton("app.ItemManager")
        local catalog = m and m:get_field("_ItemCatalog")
        -- (Grace's photo is category Other, sorted with the key items: either counts)
        local ok, c = pcall(function()
            local d = catalog:call("getValue(app.ItemID, app.ItemDetailData)", id, nil)
            local c1 = d:get_field("_ItemCategory"):call("ToString")
            local c2 = d:get_field("_ItemSortCategory"):call("ToString")
            return (c1 == "KeyItem" or c2 == "KeyItem") and "KeyItem" or c1
        end)
        cat = ok and c or false
        fresh.key_cats[name] = cat
    end
    return cat == "KeyItem", name
end

fresh.cat_of = function(name)
    if fresh.key_cats[name] == nil then
        local f = sdk.find_type_definition("app.ItemID"):get_field(name)
        local ok, id = pcall(function() return f:get_data(nil) end)
        if ok and id then is_key_item(id) end
    end
    return fresh.key_cats[name]
end

-- key item name -> { {inv, key}, ... } in our hands (mod58: weapons too when asked for)
local function key_panels(weapons)
    local out = {}
    for _, inv in pairs(hand_inventories()) do
        for _, st in ipairs(elements(inv:call("getPanelStates")) or {}) do
            local key_item, name = is_key_item(st:call("get_ItemID"))
            if key_item or (weapons and name and fresh.key_cats[name] == "Weapon") then
                out[name] = out[name] or {}
                table.insert(out[name], { inv = inv, key = st:call("get_Key") })
            end
        end
    end
    return out
end

fresh.key_panels = key_panels

-- (inside the game's GUI update)
fresh.dedupe_keys = function()
    if not fresh.active or fresh.kit_ids == nil or me.go == nil then return end
    local cur = key_panels()
    local base = fresh.key_base
    if base == nil then
        base = {}
        for name, list in pairs(cur) do base[name] = #list end
        fresh.key_base = base
        return
    end
    local t = now()
    local quiet = t - (world.picked_t or -100) > 5 and t - (box.used_t or -100) > 10
    for name, list in pairs(cur) do
        local had = base[name] or 0
        if #list > had and had >= 1 and quiet and fresh.kit_ids[name] then
            local n = 0
            for i = #list, had + 1, -1 do
                if box.remove_panel(list[i].inv, list[i].key) then n = n + 1 end
            end
            fresh.keys_removed = (fresh.keys_removed or 0) + n
            say("the story gave you %s again (you had it from the last co-op session): took the extra copy out (%d)", name, n)
        else
            base[name] = #list
        end
    end
    for name in pairs(base) do
        if cur[name] == nil then base[name] = 0 end
    end
end

-- Key items the story hands out go to every player. A scene gives one only to the game that played it
-- (the hotel in the prologue: Grace's photo and a key went to the guest who made the discoveries, the
-- host and the other guest never got them, 3-player stand). A key item that shows up in our hands with
-- no pickup (5 s) or item box use (10 s) just before is the story's: its name goes to everyone in the
-- chapter, and a game that doesn't hold one gets it once (MSG.KEY_GIVE; inside the GUI update).
fresh.share = { base = nil, chapter = "", got = {}, want = {}, next = 0 }
ext.keys_ctrl = function(from, data)
    local _, chapter, name = string.unpack("<Bs1s1", data)
    ext.dbg("story item: the partner's story gave %s in %s", name, chapter)
    -- (mod64) kept for 10 minutes when we aren't in that chapter yet, or are loading: it was dropped, and what a
    -- chapter hands out at its start never came to the one who loaded slower
    fresh.share.want[name] = from
    fresh.share.want_t = fresh.share.want_t or {}
    fresh.share.want_ch = fresh.share.want_ch or {}
    fresh.share.want_t[name], fresh.share.want_ch[name] = now(), chapter
end
-- (mod64) Weapons our character had at the end of the last chapter and has neither in hand nor in the item box now. 30 s
-- for the game to give them back; then those the partner's same character still carries come from them: the
-- game didn't take them away, they got lost here on the way.
ext.lost_weapons = function(old, cur, user)
    local names, n, boxed = {}, 0, fresh.names_in(nil, true)
    for k in pairs(old) do
        local u, name = k:match("^(%S+) (.+)$")
        if u == user and not cur[k] and not boxed[name] and fresh.cat_of(name) == "Weapon" then names[name], n = true, n + 1 end
    end
    if n == 0 then return nil end
    ext.dbg("%d weapon(s) of %s didn't come along into %s", n, user, me.chapter)
    return { names = names, user = user, t = now() }
end
ext.lost_tick = function(t)
    local l = ext.lost
    if l == nil or t - l.t < 30 then return end
    if t - l.t > 600 then ext.lost = nil return end
    if me.go == nil or not world_shared() or ext.hand_user() ~= l.user then return end
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and p.chapter == me.chapter and t - (p.last or 0) < 3 and p.appear and p.appear.kind == me.kind then
            ext.lost = nil
            ext.arms_t, ext.arms_only = t, l
            send_ctrl(string.pack("<Bs2", MSG.ARMS, "?"), pid)
            return
        end
    end
end
-- (mod62) the log: weapons and key items each character carries on arriving in a chapter, and each one that comes or goes
ext.inv_log = function()
    if fresh.title then ext.inv_seen, ext.lost = nil, nil end -- another save may be loaded from there
    if me.go == nil or me.chapter == "" or (ext.settled and not ext.settled()) then return end
    local cur = {}
    for user, inv in pairs(hand_inventories()) do
        for _, x in ipairs(box.read_box(inv)) do
            local name = x.e:match("^[^|]*")
            local cat = fresh.cat_of(name)
            if cat == "Weapon" or cat == "KeyItem" then cur[user .. " " .. name] = true end
        end
    end
    local old = ext.inv_seen
    ext.inv_seen = { chapter = me.chapter, list = cur }
    if old == nil or old.chapter ~= me.chapter then
        local l = {}
        for k in pairs(cur) do l[#l + 1] = k end
        table.sort(l)
        ext.dbg("carried on arriving (playing %s): %s", ext.hand_user(), #l > 0 and table.concat(l, ", ") or "no weapons or keys")
        ext.lost = old and ext.lost_weapons(old.list, cur, ext.hand_user()) or nil
        return
    end
    for k in pairs(cur) do if not old.list[k] then ext.dbg("carried: + %s", k) end end
    for k in pairs(old.list) do if not cur[k] then ext.dbg("carried: - %s", k) end end
end
ext.keys_gui = function()
    local sh = fresh.share
    local t = now()
    if t < sh.next then return end
    sh.next = t + 1
    pcall(ext.inv_log)
    pcall(ext.lost_tick, t)
    pcall(ext.wheel_tick, t) -- (mod69)
    -- (mod43) the baseline goes while not shared: keys picked up alone were sent on coming back, into the
    -- partner's hands without the pickup (the scene never started)
    if me.go == nil or not world_shared() then sh.base = nil return end
    if sh.chapter ~= me.chapter then sh.chapter, sh.base = me.chapter, nil end -- (mod64: the ones to come stay)
    -- (mod39) and after a load (keys back from a reload) or once our kit is restored: those keys aren't
    -- new, and sent they put a key in the partner's hands without its pickup (scene never started)
    if sh.loaded ~= me.loaded_at or sh.kit_t ~= fresh.kit_applied_t then
        -- (mod64) a real load: what we got before it may be gone with the old world, it can come again
        if sh.loaded ~= me.loaded_at and not me.redetect_same then sh.got = {} end
        sh.loaded, sh.kit_t, sh.base = me.loaded_at, fresh.kit_applied_t, nil
    end
    if ext.settled and not ext.settled() then return end
    local cur = key_panels(true) -- (mod58) a weapon the story hands to one player goes to the other as well
    local base = sh.base
    if base == nil then
        base = {}
        for name, list in pairs(cur) do base[name] = #list end
        sh.base = base
        return
    end
    -- what a partner's story gave: ours too, once (a key we already hold or had is left alone)
    for name, from in pairs(sh.want) do
      local weapon = fresh.cat_of(name) == "Weapon"
      local age, ch = t - ((sh.want_t or {})[name] or 0), (sh.want_ch or {})[name]
      if ch and ch ~= me.chapter then -- (mod64) not there yet
        if age > 600 then sh.want[name] = nil end
      elseif t < ((sh.retry or {})[name] or 0) then
        -- (mod64) no room a moment ago
      else
      -- (mod58) a weapon waits 15 s: our own story may be about to give it (two of it otherwise)
      if not weapon or cur[name] or age > 15 then
        local done = true
        local pk = peers[from] and peers[from].appear and peers[from].appear.kind
        if cur[name] == nil and not sh.got[name] and not (weapon and (pk ~= me.kind or fresh.names_in(nil, true)[name])) then
            local ok_i, inv = pcall(function()
                return me.go:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment")):get_field("_Inventory")
            end)
            if ok_i and inv and box.add_entry(inv, name .. "|1|0|@0,0") then
                sh.got[name], sh.added_t, base[name] = true, t, 1
                if weapon then pcall(ext.sync_weapons) end
                local p = peers[from]
                say("%s's story gave you %s too", p and p.name or "your partner", name)
            else -- (mod64) no room: it was lost for good. Tried again every 5 s.
                done = false
                sh.retry = sh.retry or {}
                if sh.retry[name] == nil then say("no room for %s, which the story gives you: free some space in your bag", name) end
                sh.retry[name] = t + 5
            end
        end
        if done then
            sh.want[name] = nil
            if sh.retry then sh.retry[name] = nil end
        end
      end
      end
    end
    -- (mod13) a key item picked up goes to the partner too (it was only the story's): one player picked it
    -- up, the connection dropped and neither had it after. Not one taken from the item box (it was ours).
    -- (mod24) a key item picked up is NOT sent again (mod13 sent it): each player picks up their own
    -- copy, which also sets the story's pickup (a key handed over in hand opened the door but its scene
    -- never started). A lost one is kept by the inventory saved every 5 s, or recovered from the menu.
    local quiet = t - (world.picked_t or -100) > 5 and t - (box.used_t or -100) > 10 and t - (sh.added_t or -100) > 3
    -- (mod59) money spent just before: that weapon was bought
    local okm, money = pcall(function()
        local m = 0
        for _, inv in pairs(hand_inventories()) do m = m + (inv:call("get_Moneys") or 0) end
        return m
    end)
    if okm then
        if sh.money and money < sh.money then sh.spent_t = t end
        sh.money = money
    end
    local bought = t - (sh.spent_t or -100) < 10
    for name, list in pairs(cur) do
        if #list > (base[name] or 0) and quiet and not sh.got[name] and not (bought and fresh.key_cats[name] == "Weapon") then
            sh.got[name] = true
            send_ctrl(string.pack("<Bs1s1", MSG.KEY_GIVE, me.chapter, name))
            sh.sent = (sh.sent or 0) + 1
        end
        base[name] = #list
    end
    for name in pairs(base) do
        if cur[name] == nil then base[name] = 0 end
    end
end

-- (mod58) "Give me the weapons my partner has": the partner sends the weapons of both characters, the ones we have
-- neither in our hands nor in the item box are added.
ext.arms_ask = function()
    if me.go == nil or not world_shared() then say("weapons: your partner has to be in your chapter") return end
    ext.arms_t, ext.arms_only = now(), nil
    send_ctrl(string.pack("<Bs2", MSG.ARMS, "?"))
    say("weapons: asked your partner")
    -- (mod64) the flashlight as well, when their same character has it
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID and (p.light_bits or 0) & 1 ~= 0 and p.appear and p.appear.kind == me.kind then
            ext.later(function() ext.torch_fix("your partner has it") end)
            break
        end
    end
end
ext.arms_ctrl = function(from, data)
    local _, s = string.unpack("<Bs2", data)
    if me.go == nil then return end
    ext.later(function()
        if s == "?" then
            local t = {}
            for user, inv in pairs(hand_inventories()) do
                for _, x in ipairs(box.read_box(inv)) do
                    if fresh.cat_of(x.e:match("^[^|]*")) == "Weapon" then t[#t + 1] = user .. "=" .. x.e end
                end
                t[#t + 1] = user .. "=#level|" .. tostring(inv:call("get_Level") or 0) -- (mod64) the bag's size
            end
            send_ctrl(string.pack("<Bs2", MSG.ARMS, "!" .. table.concat(t, ";")), from)
            return
        end
        if ext.arms_t == nil or now() - ext.arms_t > 20 then return end -- never one we didn't ask for
        ext.arms_t = nil
        local invs, n = hand_inventories(), 0
        local only = ext.arms_only -- (mod64) see ext.lost_tick
        ext.arms_only = nil
        for user, lv in s:sub(2):gmatch("([^;=]+)=#level|(%d+)") do -- first: there must be room for the rest
            local inv, want = invs[user], tonumber(lv)
            local have = inv and inv:call("get_Level")
            if not only and type(have) == "number" and want > have and pcall(inv.call, inv, "setLevel", want) then
                say("your bag is as big as your partner's now")
            end
        end
        for user, e in s:sub(2):gmatch("([^;=]+)=([^;]+)") do
            local inv, name = invs[user], e:match("^[^|]*")
            if inv and (only == nil or (only.user == user and only.names[name])) and fresh.cat_of(name) == "Weapon" and not fresh.names_in(inv, true)[name] then
                if box.add_entry(inv, e) then
                    n = n + 1
                    say("weapons: %s added", name)
                else
                    say("weapons: no room for %s: free some space and ask again", name)
                end
            end
        end
        if n > 0 then pcall(ext.sync_weapons) else say("weapons: nothing added (in your hands or the item box already, or no room)") end
        fresh.kit_applied_t = now() -- the share takes its baseline again: these aren't the story's
    end)
end

local function kit_file(host)
    return "re9coop_coop_" .. tostring(host) .. ".json"
end

local function store_kit(why)
    if not fresh.active or fresh.host == nil or me.go == nil or fresh.phase ~= "playing" then return end
    local ok, kit = pcall(read_kit)
    if not ok or next(kit) == nil then return end
    fresh.saved_t = now()
    -- (mod13) written only when it changed (checked every 5 s, was every 2 minutes: a key item picked up
    -- just before the connection dropped was gone after joining again)
    local sig = json.dump_string(kit)
    if sig == fresh.kit_sig and not why then return end
    fresh.kit_sig = sig
    fs.write(kit_file(fresh.host), json.dump_string({ kit = kit, chapter = me.chapter, user = ext.hand_user(), t = os.time() }))
    if why then say("your things in the co-op playthrough are kept (%s)", why) end
end
ext.fresh_store = store_kit

local function chap_rank(ch)
    if type(ch) ~= "string" then return nil end
    local a, b = ch:match("^Chap(%d+)_(%d%d)")
    if a and b then return tonumber(a) * 100 + tonumber(b) end
    return nil
end

local function active_hand_user()
    if me.go then
        local ok_u, eq_u = pcall(function()
            local eq = me.go:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment"))
            local inv = eq and eq:get_field("_Inventory")
            local k = inv and inv:get_field("_InventoryKey")
            return k and k:get_field("_User"):call("ToString")
        end)
        if ok_u and type(eq_u) == "string" and eq_u ~= "" then return eq_u end
    end
    return me.kind == "cp_A000" and "User01" or "User00"
end

ext.hand_user = active_hand_user

local function load_kit(host, target_chapter)
    local ok, s = pcall(fs.read, kit_file(host))
    if not ok or s == nil or s == "" then return nil end
    local ok2, d = pcall(json.load_string, s)
    if not (ok2 and type(d) == "table" and type(d.kit) == "table") then return nil end
    if type(target_chapter) == "string" and target_chapter ~= "" and type(d.chapter) == "string" and d.chapter ~= "" then
        if (target_chapter == "Chap1_00" or target_chapter == "Chap1_01") and d.chapter ~= "Chap1_00" and d.chapter ~= "Chap1_01" then
            return nil
        end
        local tr, sr = chap_rank(target_chapter), chap_rank(d.chapter)
        if tr and sr and tr < sr then return nil end
        -- (mod62) kept in another chapter with the other character: this one starts with what the chapter gives (the
        -- host's world has it), not with what they had the last time they were played
        local cur_u = active_hand_user()
        if d.user and d.user ~= cur_u and (d.chapter:match("^(Chap%d+_%d%d)") or d.chapter) ~= (target_chapter:match("^(Chap%d+_%d%d)") or target_chapter) then
            d.kit[cur_u] = nil
            say("%s starts this chapter with the chapter's own things", cur_u)
        end
    end
    return d.kit
end

local function end_playthrough(why)
    if not fresh.active then return end
    fresh.kit_ids, fresh.key_base = nil, nil
    fresh.active, fresh.phase, fresh.expect_chapter, fresh.fill_user = false, nil, nil, nil
    say("co-op playthrough over (%s): your game saves as usual again", why)
end

-- at the main menu: a new game, right in the host's chapter, on the host's difficulty (GUI update)
local function start_new_game(chapter, difficulty)
    if ext.lobby_close then ext.lobby_close(true) end
    local tfc = title_controller()
    local mg = sdk.get_managed_singleton("app.MainGameFlowManager")
    if tfc == nil or mg == nil then return false end
    local dm = sdk.get_managed_singleton("app.GameDifficultyManager")
    local id = static_of(T_DIFFICULTY, difficulty)
    if dm and id then pcall(dm.call, dm, "setNewGameDifficulty", id) end
    fresh.expect_chapter = chapter
    pcall(mg.call, mg, "resetOverrideNextJumpScene")
    pcall(mg.call, mg, "set_IsBattleReadyJump(System.Boolean)", false)
    pcall(mg.call, mg, "setFoundFootageJump(System.Boolean)", false)
    pcall(mg.call, mg, "setNewGameSceneName", chapter)
    tfc:call("onNewGame")
    pcall(mg.call, mg, "setNewGameSceneName", chapter)
    return true
end

do
    local T_MG = sdk.find_type_definition("app.MainGameFlowManager")
    local m_su = T_MG and T_MG:get_method("app.IGameSlotSaveHandler.setupNewgame")
    if m_su then
        sdk.hook(m_su, function()
            if fresh.active and fresh.via == "newgame" and fresh.expect_chapter then
                local mg = sdk.get_managed_singleton("app.MainGameFlowManager")
                if mg then pcall(mg.call, mg, "setNewGameSceneName", fresh.expect_chapter) end
            end
        end, nil)
    end
end

-- game-slot saves are skipped during a co-op playthrough
do
    local T_SSM = sdk.find_type_definition("app.SaveServiceManager")
    local skipped = false
    local function post(retval)
        if skipped then
            skipped = false
            return sdk.to_ptr(1) -- taken (its _SaveFinished comes below)
        end
        return retval
    end
    -- a skipped save still reports done: its requester waits for the request's _SaveFinished (the
    -- clear screen's "Next" did nothing after a skipped save; a typewriter would wait the same way):
    -- Success a frame later, nothing written
    local finish = {}
    local function finish_later(arg)
        local ok, fin = pcall(function()
            local nv = sdk.to_valuetype(arg, "System.Nullable`1<app.SavedataSaveRequestArgs>")
            if not nv:get_field("_HasValue") then return nil end
            return nv:get_field("_Value"):get_field("_SaveFinished")
        end)
        if ok and fin then
            local okr, held = pcall(fin.add_ref, fin)
            if okr and held then fin = held end
            finish[#finish + 1] = { fin = fin, t = now() + 0.2 }
        end
    end
    re.on_pre_application_entry("UpdateBehavior", function()
        if #finish == 0 then return end
        local t, keep = now(), {}
        for _, e in ipairs(finish) do
            if t < e.t then
                keep[#keep + 1] = e
            else
                -- once per request (the test stand's save guard may report the same one)
                local once = _G.re9coop_save_done or {}
                _G.re9coop_save_done = once
                local a = e.fin:get_address()
                if not (once[a] and os.clock() - once[a] < 5) then
                    once[a] = os.clock()
                    pcall(function()
                        local info = sdk.create_instance("app.SavedataSaveResultInfo"):add_ref()
                        info:call("set_Result", 1) -- app.SaveServiceProcessResult.Success
                        e.fin:call("Invoke", info)
                    end)
                end
                pcall(e.fin.release, e.fin)
            end
        end
        finish = keep
    end)
    for _, sig in ipairs({
        "requestSave(app.SaveSlotCategory, app.SaveSlotSelectionMethod, System.Nullable`1<app.SavedataSaveRequestArgs>)",
        "requestSave(app.SaveSlotCategory, System.Int32, System.Nullable`1<app.SavedataSaveRequestArgs>)",
        "requestSaveCore(app.SaveSlotCategory, System.Int32, System.Nullable`1<app.SavedataSaveRequestArgs>)",
        "requestSave(app.SaveSlotIndex, System.Nullable`1<app.SavedataSaveRequestArgs>)",
        "requestSave(app.SaveSlotAddress, System.Nullable`1<app.SavedataSaveRequestArgs>)",
    }) do
        local m = T_SSM:get_method(sig)
        local by_category = sig:find("SaveSlotCategory", 1, true) ~= nil
        if m then
            local last = 2 + m:get_num_params() -- the request's arguments
            sdk.hook(m, function(args)
                skipped = false
                local block, reason = fresh.active, nil
                if not block and ext.should_block_game_save then
                    block, reason = ext.should_block_game_save()
                end
                if not block then return end
                if by_category and (sdk.to_int64(args[3]) & 0xFFFFFFFF) == CAT_SYSTEM then return end
                skipped = true
                if reason == "swapped" and now() >= (fresh.swap_warn_t or 0) then
                    fresh.swap_warn_t = now() + 4
                    say("save skipped while playing a non-story character: restore story character to save")
                end
                finish_later(args[last])
                return sdk.PreHookResult.SKIP_ORIGINAL
            end, post)
        end
    end
    -- a load in the playthrough (game over, "Restart", "Load"): the host's last world comes up again
    -- (without one, the guest's own save loads and the playthrough ends there)
    for _, m in ipairs(T_SSM:get_methods()) do
        if m:get_name() == "requestLoad" then
            sdk.hook(m, function()
                if not fresh.active or fresh.world_on then return end
                pcall(store_kit, "loading")
                if fresh.world then
                    hook_restores()
                    fresh.world_on, fresh.subs, fresh.phase, fresh.t, fresh.load_go = true, 0, "loading_world", now(), me.go_addr
                    -- (mod42) counted from 0 for this load: after a few game overs the handlers went past their
                    -- count and loaded the guest's own save (wrong place, frozen)
                    fresh.restored, fresh.restore_n, fresh.own_keys = {}, {}, nil
                    say("loading the host's world again")
                    local g = guest_session()
                    if g then send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_WORLD), g.owner) end
                else
                    fresh.active, fresh.phase = false, nil
                    say("co-op playthrough over: your own last save loads (join from the main menu again)")
                end
            end, nil)
        end
    end
end

-- the screen stayed black after a chapter change (the game's fade wasn't lifted): fade it in
-- (only for 2 minutes after a scene change the mod brought about: a chapter followed, a co-op
-- playthrough started, the partner's cutscene skip; the game's own fades are left alone)
local T_PLAYER_UPDATER = sdk.typeof("app.PlayerUpdaterBase")

local function same_chap(a, b)
    if a == nil or b == nil then return false end
    return a == b or (a:match("^(Chap%d+_%d%d)") or a) == (b:match("^(Chap%d+_%d%d)") or b)
end

local function unlock_stuck_player()
    local lf = sdk.get_managed_singleton("app.LevelFlowManager")
    if lf then
        pcall(lf.call, lf, "set_IsLevelFlowInteractLock", false)
        pcall(lf.call, lf, "set_IsLevelFlowPauseLock", false)
    end
    if ext.release_holder then pcall(ext.release_holder) end -- (mod55)
    local up = me.go and me.go:call("getComponent(System.Type)", T_PLAYER_UPDATER)
    if up then
        pcall(up.call, up, "setInputControl")
        local ok_oc, oc = pcall(up.call, up, "get_OccupyBlackboardUnitCore")
        local ou = ok_oc and oc and oc:call("get_Unit")
        if ou then
            pcall(ou.call, ou, "requestUnlockAllTargets")
            -- clearOccupyTarget needs a target: with nil it threw NullReferenceException (v0.16.1 logs)
            local okt, tgt = pcall(ou.call, ou, "get_OccupyTarget")
            if okt and tgt then pcall(ou.call, ou, "clearOccupyTarget", tgt) end
        end
    end
end

-- (mod55) The lock on our player belongs to whoever took it (_LockUser): letting go of our own targets did
-- nothing. Its holder's unit lets go of its targets. Returns who it was, for the log.
ext.lock_holder = function()
    local up = me.go and me.go:call("getComponent(System.Type)", T_PLAYER_UPDATER)
    local unit = up and up:call("get_OccupyBlackboardUnitCore"):call("get_Unit")
    local info = unit and unit:call("get_OccupyInfo")
    if info == nil or info:get_field("<IsLocked>k__BackingField") ~= true then return nil end
    local id = info:get_field("_LockUser"):call("ToString")
    local e, what = foes.index[id], "enemy"
    if e == nil and ext.npc then e, what = ext.npc.index[id], "npc" end
    if e == nil and me.pc and me.pc:call("get_ID"):call("ToString") == id then e, what = { ctx = me.pc, kind = me.kind }, "our player" end
    return { id = id, e = e, what = e and what or "something else", purpose = info:get_field("_LockPurpose") }
end
ext.release_holder = function()
    local ok, h = pcall(ext.lock_holder)
    if not ok or h == nil then return false end
    ext.dbg("our player is held by %s %s %s (purpose %s)", h.what, tostring(h.id), tostring(h.e and h.e.kind), tostring(h.purpose))
    if h.e == nil then return false end
    local okr, err = pcall(function()
        h.e.ctx:call("get_CharacterUpdaterBase"):call("get_OccupyBlackboardUnitCore"):call("get_Unit"):call("requestUnlockAllTargets")
    end)
    ext.dbg("asked it to let go: %s", okr and "ok" or tostring(err))
    return okr
end

ext.fade_arm = function() fresh.fade_until = now() + 120 end

ext.unlock_stuck_player = unlock_stuck_player

-- (modified build) our player is in an interaction just now: a puzzle, an inspected item, a lock, a
-- gimmick's own scene (the game locks the level's interact / pause or occupies the player)
ext.player_busy = function()
    if me.go == nil then return false end
    local busy = false
    pcall(function()
        local lf = sdk.get_managed_singleton("app.LevelFlowManager")
        if lf and (lf:call("get_IsLevelFlowInteractLock") or lf:call("get_IsLevelFlowPauseLock")) then busy = true return end
        local up = me.go:call("getComponent(System.Type)", T_PLAYER_UPDATER)
        if up and up:call("get_IsOccupiedByOther") then busy = true end
    end)
    return busy
end

-- (mod51) Between two scenes of our own story the screen stays black and the player held while the next one
-- loads (351800 -> 351910: 17 s). It was taken for a fault: the fade was lifted after 5 s and the controls
-- forced, the second time 0.3 s after 351910 had been asked for, and it never played (2026-12-22). Seconds left
-- in which nobody touches the player, the fade or the story: up to 45 s after the last sign of a scene of
-- ours, while the player is held or the scenes' fade (layer 4) is down. nil: free to act.
ext.scene_chain = function()
    local c = ext.cut
    if c == nil or not c.own or me.go == nil then return nil end
    local left = 45 - (now() - math.max(c.started_t or -100, ext.cut_played or -100))
    if left <= 0 then return nil end
    if now() - (c.started_t or -100) < 10 or ext.player_busy() then return left end
    local f = sdk.get_managed_singleton("app.FadeManager")
    local ok, down = pcall(function() return f:call("isFadeOut", 4) end)
    return ok and down == true and left or nil
end
-- the menu's buttons: true (and says so) while the story is between two scenes
ext.chain_says_wait = function()
    local left = not in_cutscene() and ext.scene_chain()
    if not left then return false end
    -- (mod61) 20 s after the last scene (the longest real gap was 17 s) a second press goes through: it's stuck
    -- (2026-12-22 19:07: the player held for 45 s with every button refused)
    if left < 25 and now() - (ext.chain_asked or -100) < 8 then
        ext.dbg("a button pressed again while the story seems to move on (%.0f s left): let through", left)
        return false
    end
    if left < 25 then ext.chain_asked = now() end
    say(left < 25 and "the story may be moving on to its next scene (%.0f s at most). Still stuck? Press it again"
        or "the story is moving on to its next scene: wait (%.0f s at most), then try again", left)
    return true
end

-- (mod49) What holds our player, written to reframework/data/re9coop_stuck.txt: who occupies it, its fields and
-- the methods it has, the view mode, a grab, the gimmicks around. Only reads. In Chap3_05 the player stayed
-- "occupied" after scene 351210 with nobody else in the game (2026-12-22): by what, the log didn't say.
local stuck = { texts = {} }
stuck.describe = function(out, title, o, methods)
    out[#out + 1] = "== " .. title
    if o == nil then out[#out + 1] = "  nil" return end
    if type(o) ~= "userdata" then out[#out + 1] = "  " .. tostring(o) return end
    local td = o:get_type_definition()
    local n = 0
    while td and n < 4 do
        local tn = td:get_full_name()
        if tn == "System.Object" or tn == "via.Component" or tn == "via.Behavior" then break end
        n = n + 1
        out[#out + 1] = "  [" .. tn .. "]"
        for _, fd in ipairs(td:get_fields()) do
            if not fd:is_static() then
                local ft = fd:get_type()
                local ftn = ft and ft:get_full_name() or "?"
                -- plain values and objects only: other structs aren't read
                local plain = ft and (ft:is_primitive() or ft:is_enum() or ftn == "System.String" or not ft:is_value_type())
                if plain then
                    local ok, v = pcall(fd.get_data, fd, o)
                    local text = tostring(v)
                    if ok and type(v) == "userdata" then
                        local okt, vt = pcall(function() return v:get_type_definition():get_full_name() end)
                        text = okt and vt or "object"
                        local okn, nm = pcall(function()
                            return vt == "via.GameObject" and v:call("get_Name") or v:call("get_GameObject"):call("get_Name")
                        end)
                        if okn and nm then text = text .. " '" .. tostring(nm) .. "'" end
                    end
                    out[#out + 1] = string.format("    %s = %s", fd:get_name(), ok and text or "unreadable")
                end
            end
        end
        if methods then
            local names = {}
            for _, m in ipairs(td:get_methods()) do names[#names + 1] = m:get_name() .. "/" .. m:get_num_params() end
            out[#out + 1] = "    methods: " .. table.concat(names, " ")
        end
        td = td:get_parent_type()
    end
end
ext.stuck_report = function(why)
    local out = { string.format("#### %s %s %s: %s", os.date("%Y-%m-%d %H:%M:%S"), VERSION, tostring(me.chapter), why) }
    local function add(title, fn, methods)
        local ok, o = pcall(fn)
        if not ok then out[#out + 1] = "== " .. title .. ": " .. tostring(o) return end
        local okd, err = pcall(stuck.describe, out, title, o, methods)
        if not okd then out[#out + 1] = "  stopped: " .. tostring(err) end
    end
    local up = me.go and me.go:call("getComponent(System.Type)", T_PLAYER_UPDATER)
    local core, unit
    pcall(function() core = up:call("get_OccupyBlackboardUnitCore") unit = core:call("get_Unit") end)
    add("occupy unit", function() return unit end, true)
    -- (mod51) get_OccupyTarget doesn't exist: these do
    for _, g in ipairs({ "get_OccupiedPurpose", "get_IsSelfOccupy", "get_IsOccupiedBusy", "get_IsOccypyGrapple", "get_OccupiedByOther", "get_OccupyToOther", "get_OccupyInfo" }) do
        add(g, function() return unit:call(g) end)
    end
    local function add_list(title, fn)
        local ok, l = pcall(fn)
        local okn, n = pcall(function() return l:call("get_Count") end)
        out[#out + 1] = string.format("== %s: %s", title, ok and okn and tostring(n) or "unreadable")
        for i = 0, math.min(ok and okn and n or 0, 4) - 1 do
            add(title .. " " .. i, function() return l:call("get_Item", i) end)
        end
    end
    pcall(function() -- (mod55)
        local h = ext.lock_holder()
        out[#out + 1] = "== held by: " .. (h and string.format("%s %s %s", h.what, tostring(h.id), tostring(h.e and h.e.kind)) or "nobody")
    end)
    if not stuck.types_done then
        stuck.types_done = true
        for _, tn in ipairs({ "app.TimelineEventProcess", "app.TimelineEventMediator", "app.CharacterOccupyBlackboardUnit" }) do
            pcall(function()
                local td = sdk.find_type_definition(tn)
                out[#out + 1] = "== calls of " .. tn
                for _, m in ipairs(td:get_methods()) do
                    local ps = {}
                    for _, pt in ipairs(m:get_param_types()) do ps[#ps + 1] = pt:get_full_name() end
                    out[#out + 1] = "    " .. m:get_name() .. "(" .. table.concat(ps, ", ") .. ")"
                end
            end)
        end
        for _, x in ipairs({ { "app.TimelineEventProcess", "_CurrentPlayState" }, { "app.OccupyInfo", "_LockPurpose" } }) do
            pcall(function()
                local et = sdk.find_type_definition(x[1]):get_field(x[2]):get_type()
                local names = {}
                for _, fd in ipairs(et:get_fields()) do
                    if fd:is_static() then names[#names + 1] = fd:get_name() .. "=" .. tostring(fd:get_data(nil)) end
                end
                out[#out + 1] = "== " .. et:get_full_name() .. ": " .. table.concat(names, " ")
            end)
        end
    end
    add_list("occupy handles", function() return unit:call("get_OccupyRequestHandles") end)
    add_list("active events", function() return sdk.get_managed_singleton("app.TimelineEventMediator"):get_field("_ActiveEvents") end)
    add_list("event work list", function() return sdk.get_managed_singleton("app.TimelineEventMediator"):get_field("_WorkList") end)
    add("occupy core", function() return core end, true)
    add("player updater", function() return up end)
    add("level flow", function() return sdk.get_managed_singleton("app.LevelFlowManager") end)
    add("scenes", function() return sdk.get_managed_singleton("app.TimelineEventMediator") end)
    add("view", function() return sdk.get_managed_singleton("app.CharacterManager"):call("get_SwitchPlayerViewChecker") end)
    add("first person", function() return me.pc:call("get_IsFPSCharacter") end)
    add("view asked for by the mod", function() return cfg.perspective end)
    add("grab", function() return ext.life and ext.life.grab and ext.life.grab.ctl end, true)
    pcall(function()
        out[#out + 1] = "== around us"
        for _, e in ipairs(ext.near_gimmicks()) do
            out[#out + 1] = string.format("  %.1f m %s %s %s %s", e.dist, tostring(e.name), tostring(e.id), tostring(e.kind), table.concat(e.fields, " "))
        end
    end)
    local t = stuck.texts
    t[#t + 1] = table.concat(out, "\n")
    while #t > 6 do table.remove(t, 2) end -- the first one stays
    fs.write("re9coop_stuck.txt", table.concat(t, "\n\n") .. "\n")
    say("what holds your player: written to reframework/data/re9coop_stuck.txt")
end

-- (mod46) busy with something we began ourselves. A lock the story put on us isn't: it's often waiting for
-- the very step or change that was being held back until it ended.
ext.own_busy = function(secs)
    return ext.player_busy() and now() - (ext.own_interact_t or -100) < (secs or 60)
end

-- Outside those 2 minutes the input lock is watched too, while the world is shared, with a longer wait:
-- a partner's step (a fuse picked up, v0.16.1 tester in Chap3_10) can start a level flow here that locks
-- our input until an interaction that only the partner's game had ends; the menu and the inventory still
-- opened, the player didn't move again.
local function fade_watch(t_now)
    local armed = t_now <= (fresh.fade_until or 0)
    if not armed and not world_shared() then
        fresh.fade_since, fresh.lock_since = nil, nil
        return
    end
    if t_now < fresh.fade_t then return end
    fresh.fade_t = t_now + 0.5
    local f = sdk.get_managed_singleton("app.FadeManager")
    local gm = sdk.get_managed_singleton("app.GuiManager")
    local paused = gm and gm:call("get_ActiveGuiWithPause")
    if me.go == nil or in_cutscene() or paused then
        fresh.fade_since, fresh.lock_since = nil, nil
        return
    end
    local chain = ext.scene_chain() ~= nil -- (mod51)
    if armed and not chain and f and f:call("isAnyFadeOut") then
        fresh.fade_since = fresh.fade_since or t_now
        if t_now - fresh.fade_since > 15 then
            fresh.fade_since = nil
            ext.later(function()
                pcall(f.call, f, "clearAllFade", 0.3, "re9coop")
                for t = 0, 8 do pcall(f.call, f, "requestFadeIn", t, 0.3, nil, nil) end
                unlock_stuck_player()
            end)
            say("the screen stayed black: faded it in")
        end
    else
        fresh.fade_since = nil
    end
    if not me.down and not me.dead and not me.grabbed and t_now - (me.loaded_at or 0) > 6 then
        local lf = sdk.get_managed_singleton("app.LevelFlowManager")
        local up = me.go:call("getComponent(System.Type)", T_PLAYER_UPDATER)
        local il = lf and pcall(lf.call, lf, "get_IsLevelFlowInteractLock") and lf:call("get_IsLevelFlowInteractLock")
        local pl = lf and pcall(lf.call, lf, "get_IsLevelFlowPauseLock") and lf:call("get_IsLevelFlowPauseLock")
        local ok_o, occ = false, false
        if up then ok_o, occ = pcall(up.call, up, "get_IsOccupiedByOther") end
        if il or pl or (ok_o and occ) then
            if fresh.lock_since == nil then
                fresh.lock_since = t_now
                ext.dbg("controls locked: interact %s, pause %s, occupied %s", tostring(il), tostring(pl), tostring(ok_o and occ)) -- (mod46)
                fresh.stuck_wrote = nil
                -- began right after an interaction of our own: our puzzle / item, not a stuck lock
                fresh.lock_mine = t_now - (ext.own_interact_t or -100) < 3
            end
            -- (modified build) unlocked by itself only right after a transition. Outside one, a long lock is
            -- most often a puzzle or an inspected item being used (the atoms, a dial): unlocked after 30 s,
            -- the player was taken out of it and stood frozen with the puzzle's controls still on screen.
            -- There it only says how to get out (Insert -> Unstick my controls).
            -- (stuck on arrival: the lock began in the first 20 s after our player appeared)
            -- (mod8b) a lock that isn't ours (a partner's story step started a level flow here, a join) is
            -- undone as in the original: after a transition in 8 s, otherwise in 30 s. Only one that began
            -- with our own interaction is left alone.
            -- (mod49) twice per lock at most: while it may still be a normal scene, and once it surely isn't
            local held = t_now - fresh.lock_since
            local step = held > 20 and 2 or held > 1 and 1 or 0
            if cfg.debug_log and step > (fresh.stuck_wrote or 0) and (fresh.stuck_n or 0) < 12 then
                fresh.stuck_wrote, fresh.stuck_n = step, (fresh.stuck_n or 0) + 1
                ext.later(function() ext.stuck_report(string.format("controls locked for %.0f s", held)) end)
            end
            -- (mod46) a lock that isn't ours is mostly the story waiting for a step only the partner's game
            -- made: the two are compared after 5 s, not at the next 90 s (at most every 20 s)
            if not chain and not fresh.lock_mine and t_now - fresh.lock_since > 5 and t_now >= (fresh.lock_ask or 0)
                and ext.check and ext.check.waiting == nil and world_shared() then
                fresh.lock_ask = t_now + 20
                local st_l = session.status
                pcall(ext.check.request, (st_l and st_l.is_host) and "story" or "automatic")
            end
            if not chain and not fresh.lock_mine and t_now - fresh.lock_since > (armed and 8 or 30) then
                fresh.lock_since = nil
                -- (mod46) undone and locked again, 3 times in 5 minutes: undoing it doesn't help
                local u = fresh.unlocks or {}
                fresh.unlocks = u
                u[#u + 1] = t_now
                ext.unlock_t = t_now
                while u[1] and t_now - u[1] > 300 do table.remove(u, 1) end
                if #u >= 3 then
                    fresh.unlocks = nil
                    ext.stuck_t = t_now
                    fresh.stuck_till = t_now + 60
                    say("the story keeps locking your controls: the guest holds F9 (main menu) first, then the HOST loads the last save")
                end
                ext.later(unlock_stuck_player)
                say(armed and "player input was stuck after transition: unlocked" or "player input was locked for 30 s outside a cutscene: unlocked")
            elseif fresh.lock_mine and t_now - fresh.lock_since > 120 and not fresh.lock_hinted then
                fresh.lock_hinted = true
                say("your controls have been locked for 2 minutes: if you're stuck, Insert -> RE9 Co-op -> Unstick my controls")
            end
        else
            fresh.lock_since, fresh.lock_hinted, fresh.lock_mine = nil, nil, nil
        end
    else
        fresh.lock_since, fresh.lock_hinted, fresh.lock_mine = nil, nil, nil
    end
end

-- (mod45) the screen stayed black after a cutscene: its last fade-out is lifted by the story step that
-- follows it, and in co-op that step may not run in this game (the scene was a copy of the partner's, or
-- the flow had moved on). Only a skipped scene, a chapter change and a view switch were watched. For 90 s
-- after a scene ends, a fade layer that wasn't down before it and stays down 5 s (20 s for a scene that
-- jumps to another part) is lifted. Called directly, not through ext.later: the GUI update may be stopped.
local black = { base = {}, t = 0 }
black.layers = function(f)
    local out = {}
    for i = 0, 8 do
        local ok, v = pcall(f.call, f, "isFadeOut", i)
        if ok and v == true then out[i] = true end
    end
    return out
end
black.lift = function(f)
    pcall(f.call, f, "clearAllFade", 0.3, "re9coop")
    for i = 0, 8 do pcall(f.call, f, "requestFadeIn", i, 0.3, nil, nil) end
end
ext.scene_rescue = function() -- (mod55) see cut.watch_stuck
    local f = sdk.get_managed_singleton("app.FadeManager")
    if f then black.lift(f) end
    unlock_stuck_player()
    ext.fade_arm()
    say("a cutscene didn't start here: screen and controls back, the story goes on with your partner's")
    local best
    for id, p in pairs(peers) do
        local sn = p.snaps and p.snaps[#p.snaps]
        if id ~= LOOPBACK_ID and sn and p.chapter == me.chapter and now() - (p.last or 0) < 2 and (sn.flags or 0) & 512 == 0 then best = sn end
    end
    if best and me.go and (best.pos - me.go:call("get_Transform"):call("get_Position")):length() > 10 then
        ext.warp_to(best.pos + best.rot * Vector3f.new(0, 0, -1.0), best.rot)
        say("brought you to your partner")
    end
end
ext.black_fix = function() -- the menu's button
    local f = sdk.get_managed_singleton("app.FadeManager")
    if f then black.lift(f) end
    say("faded the screen in by hand")
end
ext.black_watch = function(t_now)
    if t_now < black.t then return end
    black.t = t_now + 0.5
    local f = sdk.get_managed_singleton("app.FadeManager")
    if f == nil or me.go == nil then black.ended, black.since = nil, nil return end
    if in_cutscene() then
        black.playing, black.ended, black.since = true, nil, nil
        return
    end
    local down = black.layers(f)
    if black.playing then
        black.playing, black.ended, black.n, black.logged = false, t_now, 0, false
    end
    if black.ended == nil or not world_shared() then
        -- some rooms keep a layer down for good: one down for 10 s of normal play isn't the scene's (a
        -- shorter one may be the fade that leads into the scene)
        if black.ended == nil then
            black.down_t = black.down_t or {}
            black.base = {}
            for i = 0, 8 do
                black.down_t[i] = down[i] and (black.down_t[i] or t_now) or nil
                if black.down_t[i] and t_now - black.down_t[i] >= 10 then black.base[i] = true end
            end
        end
        return
    end
    local names = {}
    for i in pairs(down) do if not black.base[i] then names[#names + 1] = i end end
    table.sort(names)
    if not black.logged and t_now - black.ended >= 3 then
        black.logged = true
        ext.dbg("3 s after a scene: fade layers down [%s], player busy %s", table.concat(names, ","), tostring(ext.player_busy()))
    end
    if t_now - black.ended > 90 then black.ended, black.since = nil, nil return end
    local gm = sdk.get_managed_singleton("app.GuiManager")
    if #names == 0 or me.dead or (gm and gm:call("get_ActiveGuiWithPause")) then black.since = nil return end
    black.since = black.since or t_now
    if ext.scene_chain() then return end -- (mod51) black on purpose: the next scene is loading
    if t_now - black.since < (ext.cut and ext.cut.jump and 20 or 5) or black.n >= 5 then return end
    black.since, black.n = nil, black.n + 1
    black.lift(f)
    ext.fade_arm() -- a control lock left by the same step is undone after 8 s
    say("the screen stayed black after a cutscene (layers %s): faded it in", table.concat(names, ","))
end

ext.fresh_ctrl = function(from, kind, data)
    local st = session.status
    if kind == MSG.PLAY_REQ then
        -- the lobby owner tells a guest where to start, or gives them a copy of what it carries
        if not ((st and st.is_host) or _G.re9coop_test_owner) or me.go == nil then return end -- (dev bridge: test_owner)
        local _, what = string.unpack("<BB", data)
        -- (mod42) not while our own game is still loading (chapter unknown, the save handlers mid-restore:
        -- the guest got a half-built world or chapter ""). The guest asks again every few seconds.
        if what == PLAY_PIECES then -- (mod50)
            local n, pos, tag
            tag, n, pos = string.unpack("<I2I2", data, 3)
            local list = {}
            for i = 1, math.min(n, 2000) do list[i], pos = string.unpack("<I2", data, pos) end
            if not send_pieces(from, tag, list) then what = PLAY_WORLD else return end
        end
        -- (mod50) in a scene of ours: the world packed in the last 2 minutes goes out (their request was
        -- dropped without a word, and they asked again only 30 s later)
        local pk = fresh.packed
        local have = pk and pk.chapter == me.chapter and now() - pk.t < 120 and now() - (me.loaded_at or 0) >= 5
        local in_scene = in_cutscene and in_cutscene()
        if (what == PLAY_START or what == PLAY_WORLD) and not (have and in_scene)
            and (me.chapter == "" or now() - (me.loaded_at or 0) < 5 or (in_cutscene and in_cutscene())) then
            return
        end
        if ext.world_served then ext.world_served(from) end -- (mod52)
        if what == PLAY_START then
            if ext.on_peer_left then ext.on_peer_left(from) end -- a new game there: our whole world again
            local dm = sdk.get_managed_singleton("app.GameDifficultyManager")
            local ok, d = pcall(function() return dm:call("get_DifficultyID"):call("ToString") end)
            local chapter = me.chapter:match("^(Chap%d+_%d%d)") or me.chapter
            send_ctrl(string.pack("<Bs1s1", MSG.PLAY, chapter, ok and d or ""), from)
            say("your partner starts a co-op playthrough in %s", chapter)
            send_world(from, in_scene and 120 or 8)
        elseif what == PLAY_WORLD then
            send_world(from, in_scene and 120 or 8)
        elseif what == PLAY_KIT then
            local ok, kit = pcall(read_kit)
            if ok then send_ctrl(string.pack("<Bs4", MSG.KIT, json.dump_string(kit)), from) end
        end
    elseif kind == MSG.PLAY then
        local g = guest_session()
        if fresh.phase ~= "asked" or not (g and from == g.owner) then return end
        local _, chapter, difficulty = string.unpack("<Bs1s1", data)
        fresh.host, fresh.chapter, fresh.play = from, chapter, { chapter, difficulty }
        if has_own_save() then
            fresh.phase, fresh.t, fresh.asked_again = "await_world", now(), false
            fresh.world_ready, fresh.ask_n, fresh.ask_t = false, 0, now()
            -- (an old half-come world: from before the host restarted, its number may be used again)
            if fresh.parts and now() - (fresh.parts.last_t or 0) > 20 then fresh.parts = nil end
            say("getting the host's world...")
            return
        end
        fresh.phase, fresh.t, fresh.via = "starting", now(), "newgame"
        fresh.active = true
        ext.later(function()
            if start_new_game(chapter, difficulty) then
                ext.fade_arm()
                say("starting a co-op playthrough in %s (your own saves aren't touched)", chapter)
            else
                fresh.active, fresh.phase = false, nil
            end
        end)
    elseif kind == MSG.WORLD then
        local g = guest_session()
        if not (g and from == g.owner) then return end
        local _, tag, idx, total, chunk = string.unpack("<BI2I2I2s4", data)
        local pt = fresh.parts
        if pt == nil or pt.tag ~= tag then
            pt = { tag = tag, total = total, got = 0, chunks = {} }
            fresh.parts = pt
        end
        pt.last_t = now() -- (mod42) still coming: not asked for again
        if pt.chunks[idx] == nil then
            pt.chunks[idx], pt.got = chunk, pt.got + 1
            if pt.got == 1 then say("the host's world is coming (%d pieces)", pt.total) end
        end
        if pt.got < pt.total then return end
        fresh.parts = nil
        local raw_blob = table.concat(pt.chunks)
        ext.later(function()
            local blob = raw_blob
            local flag = blob:byte(1)
            if flag == 1 then
                blob = net and net.decompress and net.decompress(blob:sub(2)) or nil
                if blob == nil then fresh.ask_t = 0 say("couldn't decompress the host's world") return end
            elseif flag == 0 then
                blob = blob:sub(2)
            end
            local okj, enc = pcall(json.load_string, blob)
            if not okj or type(enc) ~= "table" then fresh.ask_t = 0 say("the host's world didn't arrive whole") return end
            local okd, roots, missing, objs = pcall(ext.worldx.decode, enc)
            if not okd then fresh.ask_t = 0 say("couldn't unpack the host's world: %s", tostring(roots)) return end
            -- (modified build) the previous world's objects are kept, never released. Released, they took a
            -- reference from objects the game holds: the game's own statics (never add_ref'd here) and
            -- children linked by set_field (which counts nothing), freed while the restored game used
            -- them -> crashes a while after each host save. A little memory each save instead.
            fresh.world_hist = fresh.world_hist or {}
            -- (mod42) a load reading the current world: the new one waits until it's done (one load mixed two)
            if fresh.world_on and fresh.world then
                fresh.world_next = { roots = roots, objs = objs }
                return
            end
            if fresh.world_objs then fresh.world_hist[#fresh.world_hist + 1] = fresh.world_objs end
            fresh.world, fresh.world_objs = roots, objs
            if #missing > 0 then say("the host's world: %d objects this game doesn't know", #missing) end
            if fresh.phase == "await_world" and me.go == nil then
                fresh.world_ready = true -- (mod50) started from fresh_late once the menu takes it
            end
        end)
    elseif kind == MSG.KIT then
        if fresh.phase ~= "await_kit" and not (fresh.phase == "playing" and fresh.fill_user) then return end
        local _, s = string.unpack("<Bs4", data)
        local ok, kit = pcall(json.load_string, s)
        if not ok or type(kit) ~= "table" then return end
        if fresh.phase == "await_kit" then
            fresh.phase, fresh.fill_user = "playing", nil
            ext.later(function()
                local n = apply_kit(kit)
                say("you start with a copy of what the host carries (%d things)", n)
                store_kit()
            end)
        else
            local u = fresh.fill_user
            fresh.fill_user = nil
            local entry = u and kit[u]
            if entry and entry.panels and #entry.panels > 0 then
                ext.later(function()
                    local n = apply_kit({ [u] = entry })
                    if n > 0 then
                        say("copied %s's starting gear from the host (%d things)", u, n)
                        store_kit()
                    end
                end)
            end
        end
    end
end

-- our game is free: a player, no cutscene, no fade, for 3 s (a fade only counts for the first 30 s
-- after the player shows up: some rooms keep one of the fade layers down for good, and the partner's
-- locks and story then never came in)
ext.settled = function()
    return fresh.calm_since ~= nil and now() - fresh.calm_since >= 3
end

local function skip_cutscene()
    local m = sdk.get_managed_singleton("app.TimelineEventMediator")
    if m == nil or not m:call("get_IsPlayingCutScene") then return end
    fresh.skip_tries = (fresh.skip_tries or 0) + 1
    if not m:call("get_IsSkippable") then return end
    ext.cut_quiet = true
    local ok, done = pcall(m.call, m, "skip(System.Object)", m) -- the caller can't be null
    ext.cut_quiet = false
    if ok and done then
        fresh.skips = (fresh.skips or 0) + 1
        say("skipped the chapter's opening (the host has seen it)")
    end
end

ext.fresh_late = function(t_now)
    pump_world()
    -- A guest that started the chapter fresh (the host's world didn't load) may hold a weapon it can't
    -- draw: the change to it waits for good (stand, Chap3_10, 2026-12-09: Calm let go of and the change
    -- still stuck; the cause not found). 15 s of that once settled: back to the menu once, to join again
    -- through the host's world.
    if ext.fresh_fallback and me.go and ext.settled() then
        local eq = me.go:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment"))
        local ok, stuck = pcall(function()
            return eq:get_field("_isChangeEquipWeapon") == true and eq:call("get_EquipWeaponID"):call("ToString") == "Invalid"
        end)
        if ok and stuck and not (in_cutscene and in_cutscene()) then
            ext.fresh_stuck_since = ext.fresh_stuck_since or t_now
            if t_now - ext.fresh_stuck_since > 15 then
                ext.fresh_fallback, ext.fresh_stuck_since = nil, nil
                ext.f9_till = t_now + 120 -- (mod67) up to the player, not by itself
                say("your weapon can't come out in this fresh start: hold F9 to join again through the host's world")
            end
        else
            ext.fresh_stuck_since = nil
        end
        if fresh.calm_since and t_now - fresh.calm_since > 120 then ext.fresh_fallback = nil end
    end
    -- the loaded player (not the one still there when the load began)
    if fresh.world_on and me.go ~= nil and me.chapter ~= "" and fresh.phase == "loading_world"
        and (me.go_addr ~= fresh.load_go or t_now - fresh.t > 25) then
        fresh.world_on = false
        fresh.phase, fresh.t = "arrived", t_now
        if fresh.world_next then -- (mod42) the world that came during the load
            fresh.world_hist = fresh.world_hist or {}
            if fresh.world_objs then fresh.world_hist[#fresh.world_hist + 1] = fresh.world_objs end
            fresh.world, fresh.world_objs, fresh.world_next = fresh.world_next.roots, fresh.world_next.objs, nil
        end
        ext.world_tries = nil
        say("in the host's world (%d parts of it loaded)", fresh.subs)
        if fresh.join_t then -- (mod50) where the time went
            say("joined in %.0f s: %.1f s to get the world, the rest is the game's own loading", t_now - fresh.join_t, fresh.join_world or 0)
            fresh.join_t = nil
        end
        log.info(TAG .. "restored: " .. table.concat(fresh.restored or {}, ", "))
        if fresh.own_keys then say("from your own save instead (the host's wouldn't load): %s", table.concat(fresh.own_keys, ", ")) end
    end
    -- (mod50) Waiting for the host's world. A piece that didn't come: asked for alone after 1 s without a new
    -- one. Nothing at all: the whole again after 4 s, then every 5 s. (It was 30 s, then 60 s, and all of it
    -- again: a guest sat at the menu for a minute, 2026-12-22.) Never a new game in the host's chapter (mod11:
    -- the guest came up far away, frozen, without the host's progress).
    if fresh.phase == "await_world" and not fresh.world_ready then
        local pt, g = fresh.parts, guest_session()
        if g and pt and pt.got > 0 and (pt.asks or 0) < 6 then
            if t_now - math.max(pt.last_t or 0, pt.ask_t or 0) > 1 then
                pt.asks, pt.ask_t = (pt.asks or 0) + 1, t_now
                local miss = {}
                for i = 1, pt.total do if pt.chunks[i] == nil then miss[#miss + 1] = string.pack("<I2", i) end end
                send_ctrl(string.pack("<BBI2I2", MSG.PLAY_REQ, PLAY_PIECES, pt.tag, #miss) .. table.concat(miss), g.owner)
                say("the host's world: %d of %d pieces missing, asking for them", #miss, pt.total)
            end
        elseif g and t_now - (fresh.ask_t or 0) > (fresh.ask_n == 0 and 4 or 5) then
            fresh.parts = nil
            fresh.ask_t, fresh.ask_n = t_now, (fresh.ask_n or 0) + 1
            send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_WORLD), g.owner)
            say("the host's world didn't come: asking again (%d)", fresh.ask_n)
        end
    end
    -- (mod50) it's here: loaded as soon as the menu is ready. A menu that wasn't yet threw the world away
    -- and the whole join began again.
    if fresh.phase == "await_world" and fresh.world_ready and me.go == nil and t_now >= (fresh.start_t or 0) then
        fresh.start_t = t_now + 0.3
        ext.later(function()
            if fresh.phase ~= "await_world" or not fresh.world_ready or me.go ~= nil or title_controller() == nil then return end
            fresh.active, fresh.phase, fresh.t = true, "loading_world", now()
            if start_world_load() then
                fresh.world_ready = false
                ext.fade_arm()
                fresh.join_world = now() - (fresh.join_t or now())
                say("loading the host's world (your own saves aren't touched)")
            else
                fresh.active, fresh.phase = false, "await_world"
            end
        end)
    end
    local on_title_now = title_controller() ~= nil
    -- the title menu now and then lets a Continue go by (the stand's host too, 2026-12-09): ask again
    -- every 4 s (mod50, was 10) while the menu is still up, before giving up on the host's world for a fresh chapter (where
    -- story caught up as flags left the guest's weapon put away)
    if fresh.phase == "loading_world" and me.go == nil and on_title_now and fresh.world_on
        and t_now - (fresh.continue_t or fresh.t) > 4 and (fresh.continue_n or 0) < 5 then
        fresh.continue_t, fresh.continue_n = t_now, (fresh.continue_n or 0) + 1
        local tfc = title_controller()
        if tfc and pcall(tfc.call, tfc, "onContinue") then say("the title menu didn't take Continue: again (%d)", fresh.continue_n) end
    end
    if fresh.phase == "loading_world" and me.go == nil and ((on_title_now and t_now - fresh.t > 30) or (t_now - fresh.t > 150)) then
        fresh.world_on = false
        -- (mod11) the host's world is loaded again from the start, never a new game in the host's chapter
        -- (that came up far away and frozen). After 5 loads it waits at the menu and says so.
        ext.world_tries = (ext.world_tries or 0) + 1
        if fresh.world and on_title_now and ext.world_tries <= 5 then
            fresh.phase, fresh.t = "loading_world", t_now
            ext.later(function()
                if not start_world_load() then fresh.active, fresh.phase = false, nil end
            end)
            say("the host's world didn't load: loading it again (%d of 5)", ext.world_tries)
        elseif fresh.world and on_title_now then
            fresh.active, fresh.phase = false, "gave_up"
            say("the host's world doesn't load here: send both re2_framework_log.txt files. Leave and join the lobby again to retry")
        else
            fresh.active, fresh.phase = false, nil
            say("the host's world didn't load: trying again")
        end
        log.info(TAG .. string.format("restored before it stopped (%d): %s", fresh.subs or 0, table.concat(fresh.restored or {}, ", ")))
    end
    local f = sdk.get_managed_singleton("app.FadeManager")
    local fading = f and f:call("isAnyFadeOut") and t_now - (me.loaded_at or 0) < 30
    local calm = me.go ~= nil and not in_cutscene() and not fading
    if calm then fresh.calm_since = fresh.calm_since or t_now else fresh.calm_since = nil end
    -- a co-op playthrough starts in the middle of the host's chapter: its opening cutscene is skipped
    -- (3 s into it: a skip right as it starts is taken but the cutscene plays on)
    local cut_now = me.go ~= nil and in_cutscene()
    if cut_now then fresh.cut_since = fresh.cut_since or t_now else fresh.cut_since = nil end
    local expect_ok = fresh.expect_chapter == nil or me.chapter == "" or same_chap(me.chapter, fresh.expect_chapter) or (t_now - (fresh.t or t_now) >= 15)
    if fresh.active and fresh.via == "newgame" and (fresh.phase == "arrived" or (fresh.phase == "starting" and expect_ok)) and cut_now
        and t_now - fresh.cut_since >= 3 and t_now - fresh.t < 180 and t_now >= (fresh.skip_t or 0) then
        fresh.skip_t = t_now + 1
        ext.later(skip_cutscene)
    end
    if t_now >= fresh.title_t then
        fresh.title_t = t_now + 0.3 -- (mod50, was 1)
        fresh.title = me.go == nil and title_controller() ~= nil
        if fresh.title then ext.from_title = true end -- (mod46) see ext.sync_late
    end
    -- back at the main menu after playing it (not while the new game is still on its way)
    if fresh.active and fresh.title and fresh.phase ~= "starting" and fresh.phase ~= "loading_world" then
        end_playthrough("back at the main menu")
    end
    if fresh.phase == "starting" and me.go == nil and t_now - fresh.t > 90 then
        fresh.active, fresh.phase = false, nil
        say("the co-op playthrough didn't start: trying again")
    end
    if me.go then pcall(fade_watch, t_now) end
    pcall(ext.black_watch, t_now) -- (mod45)
    local st = guest_session()
    if st == nil or not cfg.fresh_join then
        if fresh.active and fresh.phase == "playing" and fresh.left_t == nil then
            fresh.left_t = t_now
            store_kit("you left the session")
        elseif fresh.active and fresh.phase == "playing" and t_now >= (fresh.away_store_t or 0) then
            fresh.away_store_t = t_now + 5 -- (mod43) still kept while away (a crash lost what came after)
            pcall(store_kit, "away")
        end
        if fresh.phase == "asked" or fresh.phase == "await_world" or fresh.phase == "gave_up" then fresh.phase = nil end
        ext.world_tries = nil
        return
    end
    -- (mod43) back after being away: the host's world as it is now (the one we had was from before: a game
    -- over would load that). Asked again after 15 s if nothing came (the host may have been loading).
    if fresh.left_t and fresh.active and me.go then
        fresh.world_ask = { t = t_now + 3, n = 0 }
    end
    local wa = fresh.world_ask
    if wa and t_now >= wa.t then
        if wa.n >= 2 or (fresh.parts and fresh.parts.got > 0) then
            fresh.world_ask = nil
        else
            wa.n, wa.t = wa.n + 1, t_now + 15
            send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_WORLD), st.owner)
        end
    end
    fresh.left_t = nil
    if me.go == nil then
        -- at the main menu: ask the host where it is
        if not fresh.active and fresh.title and (fresh.phase == nil or (fresh.phase == "asked" and t_now - fresh.t > 2.5)) then
            local prev_phase = fresh.phase
            local sent = send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_START), st.owner)
            fresh.phase, fresh.t = "asked", t_now
            if prev_phase == nil then
                fresh.join_t = t_now
                say("asking host %s to start co-op playthrough...", tostring(st.owner))
            end
            local _ = sent
        elseif not fresh.active and not fresh.title and not fresh.wait_menu_logged then
            fresh.wait_menu_logged = true
            say("in lobby (waiting for main menu before joining co-op)")
        end
        return
    end
    fresh.wait_menu_logged = nil
    if ext.fresh_hold() then
        -- if the user manually loaded their own save while awaiting host world/start, reset pending join phases
        if fresh.phase == "asked" or fresh.phase == "await_world" then
            fresh.phase, fresh.parts, fresh.play = nil, nil, nil
        end
        if not fresh.hold_logged then
            fresh.hold_logged = true
            say("in host's lobby on your own save: return to the main menu (or click 'Return to Main Menu & Join Host Fresh') to sync co-op")
        end
    else
        fresh.hold_logged = nil
    end
    if not fresh.active then return end
    if fresh.phase == "starting" and me.chapter ~= "" then
        if fresh.expect_chapter and not same_chap(me.chapter, fresh.expect_chapter) and t_now - (fresh.t or t_now) < 15 then
            return
        end
        fresh.expect_chapter = nil
        fresh.phase, fresh.t = "arrived", t_now
    elseif fresh.phase == "arrived" and ext.settled() then
        local kit = load_kit(fresh.host, me.chapter)
        if kit then
            fresh.phase, fresh.inv_check_chap = "playing", me.chapter
            ext.later(function()
                local cur_u = active_hand_user()
                local n = apply_kit(kit)
                say("your things from the last co-op session are back (%d)", n)
                fresh.saved_t = now()
                local inv = hand_inventories()[cur_u]
                local cur_n = inv and #box.read_box(inv) or 0
                local kit_n = (kit[cur_u] and kit[cur_u].panels) and #kit[cur_u].panels or 0
                if cur_n == 0 and kit_n == 0 and me.chapter ~= "Chap1_00" and me.chapter ~= "Chap1_01" then
                    fresh.fill_user, fresh.fill_t = cur_u, now()
                    send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_KIT), fresh.host)
                end
            end)
        else
            send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_KIT), fresh.host)
            fresh.phase, fresh.t, fresh.inv_check_chap = "await_kit", t_now, me.chapter
        end
    elseif fresh.phase == "await_kit" and t_now - fresh.t > 10 then
        send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_KIT), fresh.host)
        fresh.t = t_now
    elseif fresh.phase == "playing" then
        if fresh.fill_user and t_now - (fresh.fill_t or 0) > 10 then
            fresh.fill_user = nil
        end
        if me.chapter ~= "" and fresh.inv_check_chap ~= me.chapter and ext.settled() then
            fresh.inv_check_chap = me.chapter
            if me.chapter ~= "Chap1_00" and me.chapter ~= "Chap1_01" then
                ext.later(function()
                    local cur_u = active_hand_user()
                    local inv = hand_inventories()[cur_u]
                    if inv and #box.read_box(inv) == 0 then
                        local kit = load_kit(fresh.host, me.chapter)
                        if kit and kit[cur_u] and kit[cur_u].panels and #kit[cur_u].panels > 0 then
                            local n = apply_kit({ [cur_u] = kit[cur_u] })
                            if n > 0 then say("restored %s's gear (%d)", cur_u, n) end
                        else
                            fresh.fill_user, fresh.fill_t = cur_u, now()
                            send_ctrl(string.pack("<BB", MSG.PLAY_REQ, PLAY_KIT), fresh.host)
                        end
                    end
                end)
            end
        end
        if t_now >= (fresh.key_next or 0) and ext.settled() then
            fresh.key_next = t_now + 2
            ext.later(function() pcall(fresh.dedupe_keys) end)
        end
        if t_now - fresh.saved_t > 5 then pcall(store_kit) end
    end
end

ext.fresh_draw = function()
    local msg
    if fresh.phase == "await_world" then
        local pt = fresh.parts
        msg = pt and string.format("Getting the host's world... %d%%", pt.got * 100 // math.max(1, pt.total))
            or "Getting the host's world..."
    elseif fresh.phase == "loading_world" then
        msg = "Loading the host's world..."
    elseif fresh.phase == "asked" then
        -- (mod56) what the wait is for
        local st = session.status
        local hp = st and st.owner and peers[st.owner]
        local seen = hp and #hp.snaps > 0 and now() - (hp.last or 0) < 3
        msg = seen and (hp.flags or 0) & 64 ~= 0 and "Connected: the host is in a cutscene, you go in when it ends"
            or seen and "Connected: going in..."
            or "Connected: the host is loading or at the main menu, you go in once they play"
    elseif fresh.phase == "starting" then
        msg = "Starting the co-op playthrough in the host's chapter..."
    elseif me.go and (ext.fresh_hold() or (fresh.active and now() < math.max(ext.f9_till or 0, fresh.stuck_till or 0))) then
        -- (mod56) no menu needed; (mod67) and only if the player wants to
        msg = ext.fresh_hold() and "CO-OP PAUSED (your own save is loaded): hold F9 to go to the main menu and join. What you haven't saved is lost"
            or now() < (fresh.stuck_till or 0) and "STORY STUCK: you hold F9 (main menu) first, then the HOST loads the last save; you go in by yourself"
            or "You stay in the game. Only if something is wrong: hold F9 to go in again through the host's world"
        local okk, down = pcall(function() return reframework:is_key_down(0x78) end)
        if okk and down then
            fresh.f9_t = fresh.f9_t or now()
            if now() - fresh.f9_t > 1.5 and now() > (fresh.f9_next or 0) then
                fresh.f9_next = now() + 20
                ext.fresh_return_to_title()
            end
        else
            fresh.f9_t = nil
        end
    elseif session.want then
        msg = "Joining " .. session.want.name .. "..."
    end
    if msg == nil and me.go and now() < (fresh.stuck_till or 0) then -- (mod46)
        msg = "STORY STUCK: your partner holds F9 (main menu) first, then you, the HOST, load the last save"
    end
    if msg then draw.text(msg, 960 - #msg * 3.5, 80, 0xFF80FFFF) end
end

-- dev
fresh.read_kit, fresh.apply_kit, fresh.start_new_game, fresh.load_kit = read_kit, apply_kit, start_new_game, load_kit
fresh.world_blob, fresh.start_world_load, fresh.hook_restores = world_blob, start_world_load, hook_restores
end)()

-------------------------------------------------------------------------------------------------
-- sync check
-------------------------------------------------------------------------------------------------
-- What the two games share, compared (the test oracle the co-op playbook asks for: snapshots of
-- shared state from both clients, diffed). Either player asks ("Check sync with partner" in the menu,
-- and the guest by itself a minute after joining and every 5 minutes); the other answers with a
-- digest of its world: story flows, every gimmick's logical fields, the items lying about, the
-- enemies (spawned, dead, HP, where) and how its copy of us is doing. The asking side builds its own,
-- compares, says the counts and writes the details to reframework/data/re9coop_sync_report.txt
-- (the file to send when something looks wrong).
;(function()
local check = { next_auto = nil, waiting = nil, last = nil }
ext.check = check

local function round(v) return math.floor(v * 2 + 0.5) / 2 end

-- Who asked our player to be in which mental state (app.PlayerDefine.MentalState: Calm 1, Vigilance 2,
-- ...): requests by key, kept as hashes per state; the strongest one held wins. Calm puts the weapon away
-- and it can't be drawn. A story step that ends a calm part takes its request back, but steps caught up
-- from the partner only set the flags: a guest that started the chapter fresh (the host's world didn't
-- load) stayed Calm with no way to draw (stand, Chap3_10, 2026-12-09). The save carries these requests, so
-- a guest that loaded the host's world has the host's.
local function mental_sets()
    local d = me.go and me.go:call("getComponent(System.Type)", sdk.typeof("app.MentalStateDriver"))
    local dict = d and d:get_field("Unit"):get_field("_StateRequestDict")
    local out = {}
    for _, e in ipairs(dict and elements(dict:get_field("_entries")) or {}) do
        local st, h = e:get_field("key"), e:get_field("value")
        local hs = h and h:get_field("_RequestHashSet")
        if st and hs then out[st] = hs end
    end
    return out
end
check.mental_requests = function()
    local out = {}
    for st, hs in pairs(mental_sets()) do
        local keys = {}
        for _, x in ipairs(elements(hs:get_field("_entries")) or {}) do
            local hc, v = x:get_field("HashCode"), x:get_field("Value")
            if hc and hc ~= 0 and v then keys[#keys + 1] = tostring(v) end
        end
        if #keys > 0 then out[tostring(st)] = keys end
    end
    return out
end
-- the guest lets go of the requests the host doesn't have (only that way: one the host has and we don't
-- may come from where the host stands)
local function mental_follow(theirs)
    if type(theirs) ~= "table" then return 0 end
    local n = 0
    for st, hs in pairs(mental_sets()) do
        local keep = {}
        for _, k in ipairs(theirs[tostring(st)] or {}) do keep[k] = true end
        for _, k in ipairs((check.mental_requests())[tostring(st)] or {}) do
            if not keep[k] and pcall(hs.call, hs, "Remove(System.UInt32)", tonumber(k)) then n = n + 1 end
        end
    end
    return n
end

-- our side, as plain data (inside the game's GUI update: gimmick states come from store())
-- (mod44) story_only: just the story flows (the quick check after a scene, see story_repair)
local function digest(story_only)
    local d = { chapter = me.chapter, t = os.time(), flows = {}, gims = {}, items = {}, foes = {}, puppets = {} }
    d.own, d.cut = {}, in_cutscene() == true
    for hash, value in pairs(story.flows() or {}) do
        -- the steps this game took by itself, still where it left them
        if value ~= 0 and story.own_val[hash] == value then d.own[tostring(hash)] = value end
    end
    if story_only then
        d.why = "story"
        for hash, value in pairs(story.flows() or {}) do d.flows[tostring(hash)] = value end
        return d
    end
    if me.go then
        local p = me.go:call("get_Transform"):call("get_Position")
        d.pos = { round(p.x), round(p.y), round(p.z) }
    end
    for hash, value in pairs(story.flows() or {}) do d.flows[tostring(hash)] = value end
    for _, gc in ipairs(gim.contexts_of(now()) or {}) do
        local id = gim.id_of(gc)
        if id then
            local ok, _, sig = pcall(gim.state_of, gc)
            if ok and sig then d.gims[id] = sig end
        end
    end
    world.refresh(now())
    for id, core in pairs(world.items or {}) do
        local ok, spawned = pcall(function() return core:get_field("_Context"):call("get_IsSpawn") end)
        if ok then d.items[id] = spawned and 1 or 0 end
    end
    -- the game's own enemy list (the mod's index only fills while enemies are shared)
    local cm = sdk.get_managed_singleton("app.CharacterManager")
    local list = cm and cm:call("get_EnemyContextList")
    local all = {}
    for i = 0, (list and list:call("get_Count") or 0) - 1 do
        local ctx = list:call("get_Item", i)
        local okid, id = pcall(function() return ctx:call("get_ID"):call("ToString") end)
        local okk, kind = pcall(function() return ctx:call("get_KindID"):call("ToString") end)
        if okid and id then all[id] = { ctx = ctx, kind = okk and kind or "?" } end
    end
    for id, e in pairs(all) do
        local f = { k = e.kind }
        local ok = pcall(function()
            f.s = e.ctx:call("get_IsSpawn") and 1 or 0
            f.d = e.ctx:call("get_IsDead") and 1 or 0
            local hp = e.ctx:call("get_HitPoint")
            f.hp = hp and hp:call("get_CurrentHitPoint") or nil
            local go = f.s == 1 and e.ctx:call("get_GameObject")
            if go then
                local p = go:call("get_Transform"):call("get_Position")
                f.p = { round(p.x), round(p.y), round(p.z) }
            end
            f.o = foes.owner[id] == false and "partner" or "us"
        end)
        if ok then d.foes[id] = f end
    end
    -- how our copies of the other player(s) are doing (animations reach us?)
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID then
            local pup = p.puppet
            local matched, total = 0, 0
            for _, j in ipairs(pup and pup.jmap or {}) do
                total = total + 1
                if j then matched = matched + 1 end
            end
            local last = p.snaps[#p.snaps]
            d.puppets[pid] = { name = p.name, state = pup and pup.state or "none", visible = pup and pup.visible or false,
                joints = total, matched = matched, names = p.appear and #(p.appear.names or {}) or 0,
                sent_joints = last and #last.j or 0, snaps = #p.snaps, age = string.format("%.1f", now() - (p.last or 0)),
                chapter = p.chapter }
        end
    end
    d.my_joints = me.joints and #me.joints or 0
    d.mental = check.mental_requests()
    return d
end

local function n_keys(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

-- compare ours (a) with theirs (b): lines for the report and counts
local function compare(a, b, who)
    -- (an empty table comes back from JSON as nothing)
    for _, k in ipairs({ "flows", "gims", "items", "foes", "puppets" }) do a[k], b[k] = a[k] or {}, b[k] or {} end
    local out, counts = {}, { flows = 0, gims = 0, items = 0, foes = 0, gim_ids = {}, take = {}, ahead = {} }
    local function line(s) out[#out + 1] = s end
    line(string.format("sync check %s, us in %s, %s in %s", os.date("%Y-%m-%d %H:%M:%S"), tostring(a.chapter), who, tostring(b.chapter)))
    if a.chapter ~= b.chapter then line("DIFFERENT CHAPTERS: the rest compares things that can't match") end
    if a.pos and b.pos then line(string.format("positions: us %s, %s %s", table.concat(a.pos, ","), who, table.concat(b.pos, ","))) end
    -- story
    line("")
    line(string.format("story flows: %d here, %d there", n_keys(a.flows), n_keys(b.flows)))
    local fl = {}
    for h, v in pairs(a.flows) do
        local w = b.flows[h] or 0
        if w ~= v then fl[#fl + 1] = string.format("  flow %s: here %d, there %d", h, v, w) end
        if v > w then counts.ahead[#counts.ahead + 1] = { tonumber(h), v } end
    end
    for h, w in pairs(b.flows) do
        if a.flows[h] == nil and w ~= 0 then fl[#fl + 1] = string.format("  flow %s: here 0, there %d", h, w) end
    end
    counts.flows = #fl
    table.sort(fl)
    for i = 1, math.min(#fl, 40) do line(fl[i]) end
    -- gimmicks
    line("")
    line(string.format("gimmicks: %d here, %d there", n_keys(a.gims), n_keys(b.gims)))
    local gl = {}
    for id, sig in pairs(a.gims) do
        local other = b.gims[id]
        if other and other ~= sig then
            local name = "?"
            local gc = gim.by_id and gim.by_id[id]
            local ok, entries = false, nil
            if gc then
                local okb, body = pcall(function() return gc:call("get_BodyGameObject") end)
                if okb and body then name = body:call("get_Name") end
                ok, entries = pcall(gim.state_of, gc)
            end
            local mine, theirs = {}, {}
            for v in sig:gmatch("[^,]+") do mine[#mine + 1] = v end
            for v in other:gmatch("[^,]+") do theirs[#theirs + 1] = v end
            local diffs = {}
            if #mine ~= #theirs then
                diffs[1] = string.format("%d fields here, %d there", #mine, #theirs)
            else
                for i = 1, #mine do
                    if mine[i] ~= theirs[i] then
                        local e = ok and entries and entries[i]
                        diffs[#diffs + 1] = string.format("%s=%s/%s", e and (e[1]:match("[^.]+$") .. "." .. e[2]) or ("#" .. i), mine[i], theirs[i])
                    end
                end
            end
            gl[#gl + 1] = string.format("  %s %s: %s", name, id:sub(1, 8), table.concat(diffs, " "))
            if #mine == #theirs then
                -- (mod66) further on in their game: ours follows (it was sent back to ours, undone, every 90 s)
                local own, their_e = false, nil
                if ok and entries and #entries == #theirs then
                    their_e = {}
                    for i, e in ipairs(entries) do
                        if gim.personal[e[1]] then own = true end
                        their_e[i] = { e[1], e[2], e[3], math.tointeger(tonumber(theirs[i])) or 0 }
                    end
                end
                if own then -- a collectible: each player's own
                elseif their_e and not gim.back[id] and gim.behind(gim.progress(entries), gim.progress(their_e)) then
                    counts.take[#counts.take + 1] = { id, their_e, other }
                else
                    counts.gim_ids[#counts.gim_ids + 1] = id
                end
            end
        end
    end
    counts.gims = #gl
    table.sort(gl)
    for i = 1, math.min(#gl, 60) do line(gl[i]) end
    -- items lying about
    line("")
    local il = {}
    for id, s in pairs(a.items) do
        local t = b.items[id]
        if t ~= nil and t ~= s then
            il[#il + 1] = string.format("  item %s: %s here, %s there", id:sub(1, 8), s == 1 and "still lying" or "taken", t == 1 and "still lying" or "taken")
        end
    end
    counts.items = #il
    line(string.format("items: %d here, %d there, %d differ", n_keys(a.items), n_keys(b.items), #il))
    for i = 1, math.min(#il, 40) do line(il[i]) end
    -- enemies
    line("")
    local el = {}
    for id, f in pairs(a.foes) do
        local g = b.foes[id]
        if g == nil then
            if f.s == 1 and f.d == 0 then el[#el + 1] = string.format("  %s %s: alive here, not in %s's game", f.k, id:sub(1, 8), who) end
        else
            local why = {}
            if f.d ~= g.d then why[#why + 1] = string.format("dead here %d there %d", f.d, g.d) end
            if f.s ~= g.s then why[#why + 1] = string.format("spawned here %d there %d", f.s, g.s) end
            if f.p and g.p then
                local dx, dy, dz = f.p[1] - g.p[1], f.p[2] - g.p[2], f.p[3] - g.p[3]
                local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
                if dist > 3 then why[#why + 1] = string.format("%.0f m apart", dist) end
            end
            if f.hp and g.hp and f.d == 0 and math.abs(f.hp - g.hp) > 1 then why[#why + 1] = string.format("HP %d/%d", f.hp, g.hp) end
            if #why > 0 then el[#el + 1] = string.format("  %s %s (run by %s): %s", f.k, id:sub(1, 8), f.o, table.concat(why, ", ")) end
        end
    end
    for id, g in pairs(b.foes) do
        if a.foes[id] == nil and g.s == 1 and g.d == 0 then el[#el + 1] = string.format("  %s %s: alive in %s's game, not here", g.k, id:sub(1, 8), who) end
    end
    counts.foes = #el
    table.sort(el)
    line(string.format("enemies: %d here, %d there, %d differ", n_keys(a.foes), n_keys(b.foes), #el))
    for i = 1, math.min(#el, 60) do line(el[i]) end
    -- the player copies
    line("")
    line(string.format("our player: %d joints; %s's: %s", a.my_joints or 0, who, tostring(b.my_joints)))
    for side, d in pairs({ ["our copy of them"] = a, ["their copy of us"] = b }) do
        for _, p in pairs(d.puppets or {}) do
            line(string.format("%s (%s): %s, visible %s, joints matched %d of %d (names %d, a pose carries %d), %d poses kept, last %s s ago, in %s",
                side, tostring(p.name), p.state, tostring(p.visible), p.matched, p.joints, p.names, p.sent_joints, p.snaps, p.age, tostring(p.chapter)))
        end
    end
    return out, counts
end

-- (mod44) The host takes the story steps the guest's own game made and the host's never got. The check only
-- moved the guest on: a scene the guest started alone (the host far, loading or in a scene of its own)
-- left the host's story behind for good, and the host's world is the one that counts: nobody could go on
-- unless the host did it all (Chap3_40, 2026-12-21: flow 2451384622 at 100 here, 300 in the guest's game).
-- Forward only, only steps the guest's own game took, and only when two checks 8 s apart say the same
-- (a step on its way isn't a lost one). At most 3 times for the same step.
local function story_repair(ours, theirs, from)
    local st = session.status
    if not (st and st.is_host) or not cfg.story_sync or not world_shared() then return end
    if theirs.chapter ~= me.chapter or ours.chapter ~= me.chapter then return end
    if ext.old_world and ext.old_world(from) then return end -- (mod53)
    local old, cand, t, n, waiting = check.behind or {}, {}, now(), 0, false
    local calm = not ours.cut and not theirs.cut and #story.wait == 0 and (ext.settled == nil or ext.settled())
        and not ext.own_busy() -- (mod46) was: any lock, also the one that waits for these steps
    for h, w in pairs(theirs.own or {}) do
        local v = (ours.flows or {})[h] or 0
        if type(w) == "number" and w > v and (theirs.flows or {})[h] == w then
            local c = old[h]
            if c == nil or c.v ~= v or c.w ~= w or c.chapter ~= me.chapter then
                c = { v = v, w = w, t = t, tries = 0, chapter = me.chapter }
            end
            cand[h] = c
            if c.tries < 3 then
                if calm and t - c.t >= 8 then
                    c.tries, c.t = c.tries + 1, t
                    ext.story_own = true
                    pcall(story_ctrl, from, MSG.STORY_FWD, string.pack("<Bs1I4i4", MSG.STORY_FWD, me.chapter, tonumber(h), w))
                    ext.story_own = nil
                    ext.dbg("story: flow %s was %d here, %d in the partner's game (their own step): taken", h, v, w)
                    n = n + 1
                end
                waiting = true
            end
        end
    end
    check.behind = cand
    check.recheck = waiting and t + 10 or nil
    if n > 0 then say("story: took %d step(s) your partner made that never got here", n) end
end

-- both games end up with the report: the request carries our side, the partner compares it with theirs
-- and answers with theirs (a partner's check used to leave nothing on the PC that was asked)
local function report(ours, theirs, from, why)
    local p = peers[from]
    local lines, c = compare(ours, theirs, p and p.name or "partner")
    fs.write("re9coop_sync_report.txt", table.concat(lines, "\n"))
    check.last = c
    say("sync check (%s): %d story flows, %d gimmicks, %d items, %d enemies differ (re9coop_sync_report.txt)",
        why, c.flows, c.gims, c.items, c.foes)
    -- The host repairs what differs: a step or a gimmick change the guest's game missed stayed missed
    -- (v0.16.1 tester, Chap3_10: one flow 100/200 and four gimmicks for 25 minutes, the guest's controls
    -- gone after a fuse). The guest gets the host's flows that are ahead (forward only, as a catch-up)
    -- and the differing gimmicks whole, as on joining.
    local st = session.status
    -- (mod15) "Take my partner's story progress": the flows the partner is ahead on are taken here, forward
    -- only (a scene that played in the partner's game but never here left our story behind it: door open,
    -- the story waiting for the scene)
    if why == "take" and theirs.chapter == me.chapter and world_shared() then
        local n = 0
        for h, w in pairs(theirs.flows or {}) do
            local v = (ours.flows or {})[h] or 0
            if type(w) == "number" and w > v and n < 200 then
                ext.story_manual = true -- (mod52) asked for by hand
                pcall(story_ctrl, from, MSG.STORY_FWD, string.pack("<Bs1I4i4", MSG.STORY_FWD, me.chapter, tonumber(h), w))
                ext.story_manual = nil
                n = n + 1
            end
        end
        say("took %d story step(s) your partner was ahead on", n)
        return
    end
    if st and st.is_host and theirs.chapter == me.chapter and world_shared() then
        local nf, ng = 0, 0
        story_repair(ours, theirs, from) -- (mod44; mod52 left it out, back in mod53)
        if cfg.story_sync then
            for i, e in ipairs(c.ahead or {}) do
                if i > 100 then break end
                send_ctrl(string.pack("<Bs1I4i4", MSG.STORY_FWD, me.chapter, e[1], e[2]), from)
                nf = nf + 1
            end
        end
        -- (mod39) not while the partner's changes wait in our queue (a scene, an interaction, a load): the
        -- difference was theirs not yet applied here, and our old state locked their door again (key gone)
        -- (mod48) one not loaded here only holds back itself: a single one that never loads stopped the
        -- repair of all the others for the whole chapter
        local gim_ids = {}
        for _, id in ipairs(c.gim_ids or {}) do
            if not (gim.absent or {})[id] then gim_ids[#gim_ids + 1] = id end
        end
        local gim_calm = #(gim.queue or {}) == 0
            and not (ext.settled and not ext.settled()) and not ext.own_busy(180) -- (mod46)
        if cfg.gimmick_sync and not (ext.old_world and ext.old_world(from)) then -- (mod66)
            local nt = gim.take_theirs(c.take)
            if nt > 0 then say("sync check: %d puzzle(s) / door(s) your partner had done are done here too", nt) end
        end
        if cfg.gimmick_sync and gim.resend and gim_calm then ng = gim.resend(from, gim_ids) end
        -- (mod34) enemies dead here and alive there: the guest's copy is killed (the host's world is the
        -- one that counts). A zombie the guest still saw and fought after the host's game had it dead.
        local dead_ids = {}
        for id, f in pairs(ours.foes or {}) do
            local g = (theirs.foes or {})[id]
            if f.d == 1 and g and g.d ~= 1 and #dead_ids < 200 then dead_ids[#dead_ids + 1] = id end
        end
        if #dead_ids > 0 then
            local t = { string.pack("<Bs1H", MSG.ENEMIES_DEAD, me.chapter, #dead_ids) }
            for _, id in ipairs(dead_ids) do t[#t + 1] = string.pack("<s1", id) end
            send_ctrl(table.concat(t), from)
            ng = ng + #dead_ids
            say("sync check: told your partner %d enemy(ies) are dead", #dead_ids)
        end
        -- (mod37) and the other way: dead in the guest's game, alive here, dies here (the host's world is
        -- the one saved: a zombie the guest killed where the host's copy missed the kill came back later)
        local back = 0
        for id, g in pairs(theirs.foes or {}) do
            local f = (ours.foes or {})[id]
            if g.d == 1 and f and f.d ~= 1 then
                -- also one killed here before that got up again (its kill counted as done)
                foes.peer_dead[id] = true
                foes.peer_killed[id], foes.peer_kill_tries[id], foes.peer_kill_t[id] = nil, nil, nil
                back = back + 1
            end
        end
        if back > 0 then say("sync check: killing %d enemy(ies) here that your partner killed", back) end
        if nf + ng > 0 then
            check.repairs = (check.repairs or 0) + 1
            say("sync check: sent your partner %d story step(s) and %d gimmick state(s) to catch up", nf, ng)
        end
    elseif st and not st.is_host and theirs.chapter == me.chapter and world_shared() then
        local ok, n = pcall(mental_follow, theirs.mental)
        if ok and n > 0 then say("sync check: let go of %d mood request(s) the host's story had ended (weapon could stay put away)", n) end
    end
end

local function request(why)
    local p = partner_to_follow and partner_to_follow()
    if p == nil or p.id == LOOPBACK_ID then return "no partner" end
    check.waiting = { id = p.id, t = now(), why = why }
    ext.later(function()
        local ok, d = pcall(digest, why == "story")
        if not ok then say("sync check failed here: %s", tostring(d)) end
        local blob = string.pack("<Bs4", MSG.CHECK_REQ, ok and json.dump_string(d) or "")
        send_ctrl(blob, p.id)
        if check.waiting then check.waiting.blob, check.waiting.next = blob, now() + 12 end -- (mod61)
    end)
    return "asked " .. tostring(p.name)
end
check.request = request

ext.check_ctrl = function(from, kind, data)
    if kind == MSG.CHECK_REQ then
        local okr, _, s = pcall(string.unpack, "<Bs4", data)
        ext.later(function()
            local okj, theirs = pcall(json.load_string, okr and s or "")
            if okj and type(theirs) == "table" then theirs.chapter = ext.alias(from, theirs.chapter) end -- (mod68)
            local story_only = okj and type(theirs) == "table" and theirs.why == "story" -- (mod44)
            local ok, d = pcall(digest, story_only)
            if not ok then say("sync check failed here: %s", tostring(d)) return end
            send_ctrl(string.pack("<Bs4", MSG.CHECK, json.dump_string(d)), from)
            if story_only then
                story_repair(d, theirs, from)
                return
            end
            if okj and type(theirs) == "table" then report(d, theirs, from, "asked by your partner") end
        end)
    elseif kind == MSG.CHECK then
        local w = check.waiting
        -- (mod15) any partner's answer is taken: the host's own checks never got one ("no answer from your
        -- partner in 60 s" every time, the id we asked and the one it came from not comparing equal)
        if w == nil or (w.id ~= from and tostring(w.id) ~= tostring(from) and peers[w.id] ~= nil and peers[from] == nil) then return end
        check.waiting = nil
        local _, s = string.unpack("<Bs4", data)
        ext.later(function()
            local okj, theirs = pcall(json.load_string, s)
            if okj and type(theirs) == "table" then theirs.chapter = ext.alias(from, theirs.chapter) end -- (mod68)
            -- (mod44) a story-only answer has no gimmicks or enemies to compare
            local story_only = okj and type(theirs) == "table" and theirs.why == "story"
            local okd, ours = pcall(digest, story_only)
            if not (okj and okd and type(theirs) == "table") then
                say("sync check failed: %s", tostring(not okd and ours or "the answer didn't read"))
                return
            end
            if story_only then
                story_repair(ours, theirs, from)
                return
            end
            report(ours, theirs, from, w.why)
        end)
    end
end

-- the guest checks by itself: a minute after it's settled in, then every 5 minutes
ext.check_late = function(t_now)
    if check.waiting and t_now - check.waiting.t > 60 then
        say("sync check (%s): no answer from your partner in 60 s", check.waiting.why)
        check.waiting = nil
    end
    -- (mod61) asked again every 12 s: a partner loading or in a menu answered nothing, and a missing step waited on
    local w = check.waiting
    if w and w.blob and t_now >= w.next and (w.tries or 0) < 3 then
        w.next, w.tries = t_now + 12, (w.tries or 0) + 1
        send_ctrl(w.blob, w.id)
    end
    local st = session.status
    local p = partner_to_follow and partner_to_follow()
    -- (mod44) the host looks again at the steps it seemed to miss
    if st and st.is_host and check.recheck and t_now >= check.recheck and check.waiting == nil then
        check.recheck = nil
        if world_shared() and p and p.id ~= LOOPBACK_ID and p.chapter == me.chapter then request("story") end
    end
    if not world_shared() or st == nil or st.is_host or p == nil or p.id == LOOPBACK_ID or p.chapter ~= me.chapter then
        check.next_auto, check.cut_t = nil, nil
        return
    end
    if in_cutscene() then check.cut_t = t_now end -- (mod44)
    if ext.settled and not ext.settled() then return end
    -- (mod44) a scene has ended in the guest's game: the story is checked 6 s later, not at the next 90 s
    if check.cut_t and t_now - check.cut_t > 6 and check.waiting == nil then
        check.cut_t = nil
        request("story")
        return
    end
    -- after a fresh start (the host's world didn't load) at once: the story was only caught up
    if check.next_auto == nil then check.next_auto = t_now + (ext.fresh_started and 5 or 60) end
    -- (mod66) a puzzle or door just done here: both games compared 8 s later (30 s apart at least)
    if gim.moved_t and t_now - gim.moved_t > 8 and t_now - (check.auto_t or -100) > 30 then check.next_auto = t_now end
    if t_now >= check.next_auto and check.waiting == nil then
        check.auto_t, gim.moved_t = t_now, nil
        check.next_auto = t_now + 90 -- (mod34) every 90 s (was 5 minutes): differences are fixed sooner
        ext.fresh_started = nil
        request("automatic")
    end
end

-- dev
check.digest, check.compare = digest, compare
end)()

-- Doors held by a scene that isn't playing. An event holds a door (GmDoorData._IsConstMode,
-- _IsMotionFollowMode: the door follows the event's motion and can't be pushed) and lets go of it when it
-- ends. Up to v0.11.1 a guest's whole-world resync (sent when the host came back from a checkpoint) carried
-- such doors from the guest's own opening event into the host's game, where no event let go of them, and
-- the host's save kept them: in Chap3_02 the security office door stayed shut (a host's save, 2026-10-17).
-- "Free stuck doors" (host or alone, outside cutscenes) lets them go and unlocks again the ones this
-- playthrough had opened (_IsDone); a door never opened stays locked as it was.
;(function()
local T_BASE = sdk.typeof("app.structure.GmBaseData")
local T_DOOR_DATA = sdk.typeof("app.structure.GmDoorData")
local T_DOUBLE_DOOR = sdk.typeof("app.GmDoubleDoorV3")
local T_GIM_CORE = sdk.typeof("app.GimmickCore")
local T_LOCK = sdk.typeof("app.GmLockV2")
local fix = { count = 0, next_t = 0 }
ext.doors_fix = fix

local function has_active_lock(comp)
    local ok, go = pcall(comp.call, comp, "get_GameObject")
    local cur = ok and go or nil
    for _ = 1, 3 do
        if cur == nil then break end
        local lk = cur:call("getComponent(System.Type)", T_LOCK)
        if lk and lk:get_field("_IsCurrLock") == true then return true end
        local okp, par = pcall(function() return cur:call("get_Transform"):call("get_Parent") end)
        cur = okp and par and par:call("get_GameObject") or nil
    end
    return false
end

local function parent_double_door(comp)
    local ok, go = pcall(comp.call, comp, "get_GameObject")
    local cur = ok and go or nil
    for _ = 1, 3 do
        if cur == nil then break end
        local dbl = cur:call("getComponent(System.Type)", T_DOUBLE_DOOR)
        if dbl then
            local okc, core = pcall(cur.call, cur, "getComponent(System.Type)", T_GIM_CORE)
            local okid, cid = pcall(function() return core and core:call("get_ContextID"):call("ToString") end)
            local gc = okid and cid and gim.by_id and gim.by_id[cid]
            local oks, sdc = pcall(function() return gc and gc:call("get_SDC") end)
            return dbl, oks and sdc and sdc:call("getStructureData(System.Type)", T_BASE) or nil
        end
        local okp, par = pcall(function() return cur:call("get_Transform"):call("get_Parent") end)
        cur = okp and par and par:call("get_GameObject") or nil
    end
    return nil, nil
end

local function unlock_base(bd, force_unlock)
    if bd == nil then return false end
    local allow = force_unlock or bd:get_field("_IsDone") == true or bd:get_field("_IsInteracted") == true
    local unlocked = false
    if allow and bd:get_field("_IsLock") == true then
        bd:set_field("_IsLock", false)
        unlocked = true
    end
    if allow and bd:get_field("_IsInteractable") == false then
        bd:set_field("_IsInteractable", true)
        unlocked = true
    end
    if allow and bd:get_field("_IsOperable") == false then
        bd:set_field("_IsOperable", true)
        unlocked = true
    end
    if unlocked then pcall(bd.call, bd, "onDirty") end
    return unlocked
end

local function stuck_doors()
    world.refresh(now())
    gim.contexts_of(now())
    local out, seen_dbl = {}, {}
    for id, door in pairs(world.doors or {}) do
        local gc = gim.by_id and gim.by_id[id]
        local ok, sdc = pcall(function() return gc and gc:call("get_SDC") end)
        local dd = ok and sdc and sdc:call("getStructureData(System.Type)", T_DOOR_DATA)
        if dd and dd:get_field("_IsConstMode") == true then
            local dbl, dbl_base = parent_double_door(door)
            if dbl then seen_dbl[dbl:get_address()] = true end
            out[#out + 1] = {
                data = dd,
                base = sdc:call("getStructureData(System.Type)", T_BASE),
                dbl = dbl,
                dbl_base = dbl_base,
                force = not has_active_lock(door),
            }
        end
    end
    for _, dbl in ipairs(world.scene_components(T_DOUBLE_DOOR)) do
        if not seen_dbl[dbl:get_address()] then
            local okc, core = pcall(function() return dbl:call("get_GameObject"):call("getComponent(System.Type)", T_GIM_CORE) end)
            local okid, cid = pcall(function() return core and core:call("get_ContextID"):call("ToString") end)
            local gc = okid and cid and gim.by_id and gim.by_id[cid]
            local oks, sdc = pcall(function() return gc and gc:call("get_SDC") end)
            local dbd = oks and sdc and sdc:call("getStructureData(System.Type)", T_BASE)
            local lbd, rbd = dbl:get_field("_LBaseData"), dbl:get_field("_RBaseData")
            local ldd, rdd = dbl:get_field("_LDoorData"), dbl:get_field("_RDoorData")
            local motion = (ldd and ldd:get_field("_IsMotionFollowMode") == true) or (rdd and rdd:get_field("_IsMotionFollowMode") == true)
            local leaf_ia = (lbd and lbd:get_field("_IsInteractable") == true) and (rbd and rbd:get_field("_IsInteractable") == true)
            if dbd and not motion and not has_active_lock(dbl)
                and (dbd:get_field("_IsDone") == true or dbd:get_field("_IsInteracted") == true or leaf_ia)
                and (dbd:get_field("_IsInteractable") == false or dbd:get_field("_IsOperable") == false)
                and dbd:get_field("_IsLock") == true then
                out[#out + 1] = { dbl = dbl, dbl_base = dbd, force = true }
            end
        end
    end
    return out
end

local function may_fix()
    local st = session.status
    local guest = st and st.state == "in_lobby" and not st.is_host
    return me.go ~= nil and not guest and not in_cutscene()
end

-- how many (counted in the game's GUI update, every 3 s while the menu is open)
fix.poll = function()
    local t = now()
    if t >= fix.next_t then
        fix.next_t = t + 3
        ext.later(function()
            local ok, list = pcall(stuck_doors)
            fix.count = (ok and may_fix()) and #list or 0
        end)
    end
    return fix.count
end

-- holds_only: a guest lets go of its own holds (never sent); the locks are the host's to open
local function free_all(holds_only)
        local n, opened = 0, 0
        for _, d in ipairs(stuck_doors()) do
            if d.data then
                d.data:set_field("_IsConstMode", false)
                d.data:set_field("_IsMotionFollowMode", false)
                pcall(d.data.call, d.data, "onDirty")
            end
            local unlocked = not holds_only and unlock_base(d.base, d.force)
            if d.dbl then
                local ldd, rdd = d.dbl:get_field("_LDoorData"), d.dbl:get_field("_RDoorData")
                for _, side in ipairs({ ldd, rdd }) do
                    if side then
                        side:set_field("_IsConstMode", false)
                        side:set_field("_IsMotionFollowMode", false)
                        pcall(side.call, side, "onDirty")
                    end
                end
                local lbd, rbd = d.dbl:get_field("_LBaseData"), d.dbl:get_field("_RBaseData")
                if not holds_only then
                    if unlock_base(lbd, d.force) then unlocked = true end
                    if unlock_base(rbd, d.force) then unlocked = true end
                    if unlock_base(d.dbl_base, d.force) then unlocked = true end
                end
                pcall(d.dbl.call, d.dbl, "updateDoubleDoorState")
            end
            if unlocked then opened = opened + 1 end
            n = n + 1
        end
        fix.count, fix.next_t = 0, now() + 3
        return n, opened
end

fix.run = function()
    ext.later(function()
        if not may_fix() then
            say("doors: only in the host's game or alone, outside cutscenes")
            return
        end
        local n, opened = free_all()
        say("freed %d stuck doors (%d you had opened before are unlocked again); save to keep it", n, opened)
    end)
end

-- By itself, once per load (host or alone): 8 s after the player shows up and the game has settled.
-- A save holds no scene that is playing, so a door held then is one of those old holds; left to the
-- button, it came back on every load until the player saved after pressing it (a tester's save in
-- Chap3_10: the nurse walked into Gm08_023 and stood there, the doors never opened again).
fix.auto_late = function(t_now)
    if me.go == nil then fix.auto_for = nil return end
    local key = tostring(me.chapter) .. ":" .. tostring(me.go_addr)
    if fix.auto_for ~= key then
        fix.auto_for, fix.auto_at = key, t_now + 8
        return
    end
    if fix.auto_at == nil or t_now < fix.auto_at then return end
    if ext.settled and not ext.settled() then return end
    fix.auto_at = nil
    ext.later(function()
        if me.go == nil or in_cutscene() then return end
        local holds_only = not may_fix()
        local ok, list = pcall(stuck_doors)
        if not ok or #list == 0 then return end
        if holds_only then
            local held = false
            for _, d in ipairs(list) do if d.data then held = true end end
            if not held then return end
        end
        local n, opened = free_all(holds_only)
        say("freed %d door(s) a scene had held in this save (%d unlocked again as this playthrough had opened them)", n, opened)
    end)
end
end)()

-------------------------------------------------------------------------------------------------
-- a lock's item left in the air
-------------------------------------------------------------------------------------------------
-- A lock opened with an item from the inventory (app.GmUseKeyItemV3: the wire on the Wrenwood
-- hotel's door, cut with the wire cutters) shows the item (its staging's _ItemObj, the cutters
-- sm90_096_00 on Gm02_026) while the player uses it; the end of that player's action hides it. When the
-- partner opened it, the lock's state and motion came here and showed the item, and no action of ours
-- ended to hide it: the cutters hung there for good in the host's and the other guest's game (v0.17.0
-- tester, 3 players, prologue). An item shown for 4 s by a lock nobody here uses is hidden, unless that
-- staging keeps it on purpose (_IsKeepItemDraw).
;(function()
local T_USE_KEY = sdk.typeof("app.GmUseKeyItemV3")
local props = { list = nil, list_t = -100, next_t = 0, shown = {}, hidden = 0 }
ext.lock_props = props

local function rebuild(t_now)
    props.list, props.list_t, props.shown = {}, t_now, {}
    for _, gc in ipairs(gim.contexts_of(t_now) or {}) do
        local go = gc:get_field("<BodyGameObject>k__BackingField")
        local c = go and go:call("getComponent(System.Type)", T_USE_KEY)
        local params = c and c:get_field("_StagingParams")
        for i = 0, (params and params:call("get_Length") or 0) - 1 do
            local sp = params:call("GetValue(System.Int32)", i)
            local item = sp and sp:get_field("_ItemObj")
            if item and not sp:get_field("_IsKeepItemDraw") then
                props.list[#props.list + 1] = { use = c, item = item, key = item:get_address() }
            end
        end
    end
end

props.late = function(t_now)
    if me.go == nil or not world_shared() then props.list = nil return end
    if t_now < props.next_t then return end
    props.next_t = t_now + 1
    if props.list == nil or t_now - props.list_t > 5 then rebuild(t_now) end
    for _, e in ipairs(props.list) do
        local ok, drawn = pcall(e.item.call, e.item, "get_DrawSelf")
        -- used here: the lock has our player (occupied) or a staging running
        local okb, busy = pcall(function()
            return e.use:get_field("_OccupyHandle") ~= nil or e.use:get_field("_CurrStagingParam") ~= nil
        end)
        if ok and drawn and okb and not busy then
            props.shown[e.key] = props.shown[e.key] or t_now
            if t_now - props.shown[e.key] >= 4 then
                props.shown[e.key] = nil
                local item = e.item
                ext.later(function() pcall(item.call, item, "set_DrawSelf", false) end)
                props.hidden = props.hidden + 1
                say("hid an item a lock your partner opened had left in the air")
            end
        else
            props.shown[e.key] = nil
        end
    end
end
end)()

-------------------------------------------------------------------------------------------------
-- saving together
-------------------------------------------------------------------------------------------------
-- When the lobby owner's game saves (an autosave or a typewriter save), the guest's game makes an
-- autosave too, the game's own way (GuiManager.AutoSaveFlow.requestAutoSave with the game's
-- default settings: an Auto slot, the empty or oldest one), so both saves hold the same moment and
-- the guest's manual slots are never written. A save is noticed by the save service's serial
-- number moving on to a game slot (not the system slot). The guest's game saves as soon as it can:
-- not in a cutscene, alive, not loading, and saving allowed there (the game blocks it in some
-- fights). To go on later: both load their latest save, host and join again; the lobby owner's world
-- (locks, story, boxes) is sent on joining.
local saves
do
local T_AUTOSAVE_ARGS = "app.GuiAutoSaveFlowRequestArgs"
local PHASE_IDLE, PHASE_UPDATE = 0, 1

saves = { serial = nil, serial_t = 0, wait_slot = nil, pending = nil, own_until = 0, stats = { sent = 0, made = 0 } }

local function save_service()
    return sdk.get_managed_singleton("app.SaveServiceManager")
end

-- the slot id holding the save with this serial number (-1 is the system slot), or nil
local function slot_of_serial(serial)
    local ssm = save_service()
    local d = ssm and ssm:get_field("_SaveSlotInfoDict")
    local entries = d and d:get_field("_entries")
    local n = d and d:get_field("_count") or 0
    for i, e in ipairs(elements(entries) or {}) do
        if i > n then break end
        local v = (e:get_field("hashCode") or -1) >= 0 and e:get_field("value") or nil
        local k = v and e:get_field("key")
        if k and v:get_field("_SerialNumber") == serial then return k:get_field("_SlotId") end
    end
    return nil
end

local function auto_save_flow()
    local gm = sdk.get_managed_singleton("app.GuiManager")
    local ok, flow = pcall(function() return gm and gm:call("get_AutoSaveFlow") end)
    return ok and flow or nil
end

local function can_save_now()
    if me.go == nil or me.pc == nil or in_cutscene() then return false end
    local hp = me.pc:call("get_HitPoint")
    if hp and (hp:call("get_CurrentHitPoint") or 0) <= 0 then return false end
    local ssm = save_service()
    if ssm == nil or ssm:call("get_IsBusy") or ssm:call("get_IsRejectingGameSlotSave")
        or ssm:call("get_IsSuppressingGameSlotSave") then
        return false
    end
    local flow = auto_save_flow()
    local phase = flow and flow:get_field("_Phase")
    return phase == PHASE_IDLE or phase == PHASE_UPDATE
end

-- an autosave, the way the game makes one
local function make_save()
    local flow = auto_save_flow()
    local args = sdk.create_instance(T_AUTOSAVE_ARGS)
    if flow == nil or args == nil then return false end
    args:add_ref()
    pcall(args.call, args, ".ctor")
    saves.own_until = now() + 30
    local ok = pcall(flow.call, flow, "requestAutoSave", args)
    if ok then
        saves.stats.made = saves.stats.made + 1
        local st = session.status
        say(st and st.is_host and "safety autosave asked for" or "saved with the host (autosave)")
    end
    return ok
end

-- (mod48) The host's safety save: 10 minutes of co-op without any save, an autosave (an Auto slot, never a
-- manual one). The game's own were far apart: 2026-12-21 was played to 18:54 and the last one was 18:35.
-- Only when all is well for 20 s: nobody down, in a scene, locked or grabbed, no story step waiting, the
-- partner here, and no lock undone in the last 5 minutes: a stuck moment must not be what's saved.
local safety = { last = nil, calm = nil }
saves.safety_ok = function(t_now)
    local st = session.status
    if not cfg.host_autosave2 or not (st and st.is_host) or loopback or not world_shared() then return false end
    if me.down or me.dead or me.grabbed or not can_save_now() or not (ext.settled and ext.settled()) then return false end
    if ext.player_busy() or #story.wait > 0 or saves.wait_slot ~= nil then return false end
    if t_now - (ext.unlock_t or -1000) < 300 or t_now - (ext.stuck_t or -1000) < 600 then return false end
    if t_now - (ext.cut_last or -1000) < 20 then return false end
    if ext.charsel and ext.charsel.is_swapped and ext.charsel.is_swapped() then return false end
    local hp = me.pc:call("get_HitPoint")
    local cur, max = hp and hp:call("get_CurrentHitPoint") or 0, hp and hp:call("get_CurrentMaximumHitPoint") or 0
    if max > 0 and cur < max * 0.3 then return false end
    local n = 0
    for pid, p in pairs(peers) do
        if pid ~= LOOPBACK_ID then
            if p.chapter ~= me.chapter or t_now - (p.last or 0) > 2 or (p.flags or 0) & FLAG_CUTSCENE ~= 0 then return false end
            n = n + 1
        end
    end
    return n > 0
end
saves.safety_tick = function(t_now)
    if t_now < (safety.next or 0) then return end
    safety.next = t_now + 1
    if safety.last == nil or safety.loaded ~= me.loaded_at then safety.last, safety.loaded = t_now, me.loaded_at end
    if t_now - safety.last < 600 then return end
    local ok, good = pcall(saves.safety_ok, t_now)
    if not (ok and good) then
        if not ok and not safety.logged then safety.logged = true say("safety autosave off: %s", tostring(good)) end
        safety.calm = nil
        return
    end
    safety.calm = safety.calm or t_now
    if t_now - safety.calm < 20 then return end
    safety.last, safety.calm = t_now - 480, nil -- again in 2 minutes if it doesn't come out
    ext.later(function()
        if make_save() then saves.own_until = 0 end -- the partner gets the world of this save too
    end)
end
saves.safety_saved = function(t_now) safety.last = t_now end

ext.saves_ctrl = function(from, kind, data)
    local st_net = session.status
    if not world_shared() or not cfg.save_with_host or not st_net or from ~= st_net.owner or st_net.is_host then return end
    -- a co-op playthrough isn't saved by the game: the mod keeps what the guest carries
    if ext.fresh and ext.fresh.active then
        if ext.fresh_store then ext.fresh_store("the host saved") end
        return
    end
    local _, chapter = string.unpack("<Bs1", data)
    saves.pending = { since = now(), chapter = chapter }
    say("the host saved: saving here too")
end

saves.late = function(t_now)
    saves.safety_tick(t_now)
    -- the lobby owner: did our game just save into a game slot?
    if t_now >= saves.serial_t then
        saves.serial_t = t_now + 1
        local ssm = save_service()
        local serial = ssm and ssm:get_field("_CurrentSaveSerialNumber")
        if serial and saves.serial == nil then
            saves.serial = serial
        elseif serial and serial ~= saves.serial then
            saves.serial, saves.wait_slot = serial, { serial = serial, till = t_now + 30 }
        end
        local w = saves.wait_slot
        if w and not (ssm and ssm:call("get_IsProcessingSave")) then
            local slot = slot_of_serial(w.serial)
            if slot ~= nil or t_now > w.till then saves.wait_slot = nil end
            local st_net = session.status
            if slot ~= nil and slot >= 0 then saves.safety_saved(t_now) end
            if slot ~= nil and slot >= 0 and world_shared() and st_net and st_net.is_host and t_now >= saves.own_until then
                send_ctrl(string.pack("<Bs1", MSG.SAVE, me.chapter))
                saves.stats.sent = saves.stats.sent + 1
                say("saved: your partner's game saves too")
                -- partners in a co-op playthrough get our world as saved (what a load of theirs brings back)
                if ext.fresh_send_world then
                    for pid, pr in pairs(peers) do
                        if pid ~= LOOPBACK_ID and #pr.snaps > 0 then ext.fresh_send_world(pid) end
                    end
                end
            end
        end
    end
    -- the guest: save once we can
    local p = saves.pending
    if p and can_save_now() then
        saves.pending = nil
        ext.later(make_save)
    elseif p and t_now - p.since > 300 then
        saves.pending = nil
        say("couldn't save with the host (no chance to in 5 minutes)")
    end
end

-- dev: the slot a serial number went to, and a save the guest way
saves.slot_of_serial, saves.make_save, saves.can_save_now = slot_of_serial, make_save, can_save_now
end

-------------------------------------------------------------------------------------------------
-- downed and revived, grabbed and rescued
-------------------------------------------------------------------------------------------------
-- Downed: while a partner is with you (same chapter, connected), the game's own "can't die" request
-- (HitPoint.NoDeath) is on, so a hit that would kill you leaves you at 1 HP, and you go down: no
-- moving, aiming or items (the game's player restrictions, requested every frame), no more damage
-- (Invincible), and a grab on you is ended. Your partner crouches next to you for a moment to get you
-- up with a third of your health. If nobody does within 30 s you come to next to your partner
-- (unless "come to next to your partner" is off: then after 90 s). If your partner leaves, or you
-- both go down, you die the game's way (game over, back to the last checkpoint).
-- Grabbed: the game's grapple controller (GrappleFsmController.requestGrapple / startGrapple with our
-- player among its participants) tells us we're held. Your partner frees you by hurting the enemy that
-- holds you (their hits on it reach your game) or by a melee attack (knife, kick) next to you; the grab
-- is ended with GrappleFsmController.forceEndGrapple, inside the game's GUI update.
;(function()
local REVIVE_TIME, BLEED_OUT, PARTNER_GONE = 2.0, 90, 10
local REVIVE_RANGE, RESCUE_RANGE = 2.4, 2.5
-- Walk, Run, Move, Terrain, Hold, InventoryOpen, Crouch, EquipmentWeapon, QuickTurn, MeleeWepAttack,
-- Stumble, Cover (the camera stays free)
local RESTRICT_DOWN = 1 | 2 | 4 | 8 | 16 | 64 | 128 | 256 | 512 | 8192 | 16384 | 32768
local LABEL = "re9coop"
local SIG_DAMAGE = "addDamageHitPoint(System.Int32, System.Boolean, System.Boolean)"
local SIG_RECOVERY = "recovery(System.Int32, app.HitPoint.RecoveryFactor)"
local M_DAMAGE = sdk.find_type_definition("app.HitPoint"):get_method(SIG_DAMAGE)
local T_GRAPPLE = sdk.find_type_definition("app.GrappleFsmController")

local life = {
    hp = nil, hp_addr = 0, nodeath = false,
    down_since = nil, lethal_t = -10, alone_since = nil, both_since = nil, invincible_until = 0,
    dead = false,         -- we died: nothing more until the game brings a new player object
    grab = nil, end_grab = false,
    revive_t = 0, revive_for = nil, rescue_t = 0,
    come_to_after = 30,   -- s down before we come to next to the partner
    stats = { downs = 0, revived = 0, rescues = 0, came_to = 0 },
}
ext.life = life

local REVIVE_GROUP_ID = 8
local REVIVE_CMD_ID = 1890601913
local function holding_interact()
    if _G.reframework then
        local okf, df = pcall(function() return _G.reframework:is_key_down(0x46) end) -- F (RE9 Interact)
        local oke, de = pcall(function() return _G.reframework:is_key_down(0x45) end) -- E
        if (okf and df) or (oke and de) then return true end
    end
    local gm = sdk.get_managed_singleton("app.GuiManager")
    local gic = gm and gm:call("get_InputController")
    if gic then
        local ok, d = pcall(gic.call, gic, "isHoldDown(app.GuiCommandInputKind)", 1)
        if ok and d then return true end
    end
    return false
end

do
    local T2010 = sdk.find_type_definition("app.UI2010GuiBehavior")
    local m2010 = T2010 and T2010:get_method("lateUpdate")
    if m2010 then
        local pending_u2010, ic_guid = nil, nil
        sdk.hook(m2010, function(args)
            pending_u2010 = life.ic_handle and sdk.to_managed_object(args[2]) or nil
        end, function(retval)
            local u = pending_u2010
            pending_u2010 = nil
            if u and life.ic_handle then
                pcall(function()
                    local op = u:get_field("_OpenParam")
                    local st = op and op:call("get_Setting")
                    local gid = st and st:call("get_GroupID")
                    local hold = st and st:call("get_HoldGaugeEnable")
                    if gid == REVIVE_GROUP_ID and hold then
                        if ic_guid == nil then
                            local gt = sdk.find_type_definition("System.Guid")
                            if gt then ic_guid = ValueType.new(gt) end
                        end
                        local ti = u:get_field("_CurrentTypeInfo")
                        if ti then
                            for _, fn in ipairs({ "<ActionText>k__BackingField", "_ActionText0" }) do
                                local tx = ti:get_field(fn)
                                if tx then
                                    if ic_guid then pcall(tx.call, tx, "set_MessageId", ic_guid) end
                                    pcall(tx.call, tx, "set_Message", "Give a hand")
                                end
                            end
                        end
                    end
                end)
            end
            return retval
        end)
    end
end

local function partners_here()
    local out = {}
    local t_now = now()
    for id, p in pairs(peers) do
        if (id ~= LOOPBACK_ID or _G.re9coop_test_life) and p.chapter == me.chapter and t_now - (p.last or 0) <= 3 then
            out[#out + 1] = p
        end
    end
    return out
end

local function partner_pos(p)
    local s = p.snaps[#p.snaps]
    return s and s.pos
end

local function my_pos()
    return me.go and me.go:call("get_Transform"):call("get_Position")
end

local function standing_partner(list)
    local mp = my_pos()
    local best, best_d
    for _, p in ipairs(list) do
        if not (p.flags and p.flags & (FLAG_DOWN | 1024) ~= 0) then
            local pp = partner_pos(p)
            local d = (pp and mp) and (pp - mp):length() or 0
            if best == nil or d < best_d then best, best_d = p, d end
        end
    end
    return best
end

local function set_nodeath(on)
    if on == life.nodeath or life.hp == nil then return end
    local ok, nd = pcall(life.hp.call, life.hp, "get_NoDeath")
    if not ok or nd == nil then return end
    if on then
        pcall(nd.call, nd, "request(System.String, System.Boolean)", LABEL, true)
    else
        pcall(nd.call, nd, "clear(System.String)", LABEL)
    end
    life.nodeath = on
end

local function go_down(t_now)
    life.down_since, life.alone_since, life.both_since = t_now, nil, nil
    me.down = true
    pcall(life.hp.call, life.hp, "set_Invincible", true)
    if life.grab then life.end_grab = true end
    life.stats.downs = life.stats.downs + 1
    say("you're down: your partner can help you up")
end

local function get_up(t_now, ratio)
    if not life.down_since then return end
    life.down_since, me.down = nil, false
    local hp = life.hp
    local max = hp:call("get_CurrentMaximumHitPoint") or 0
    local cur = hp:call("get_CurrentHitPoint") or 0
    local want = math.floor(max * ratio)
    if want > cur then pcall(hp.call, hp, SIG_RECOVERY, want - cur, nil) end
    life.invincible_until = t_now + 2 -- a moment to get away
    life.stats.revived = life.stats.revived + 1
    say("back on your feet")
end

-- nobody got us up: we come to next to a standing partner (no game over, the worlds stay together)
life.come_to = function(t_now)
    get_up(t_now, 0.35)
    life.stats.came_to = life.stats.came_to + 1
    ext.later(function()
        local p = standing_partner(partners_here())
        if p and me.pc then
            local s = p.snaps[#p.snaps]
            if s and (p.flags or 0) & 512 == 0 then
                local pos = s.pos + s.rot * Vector3f.new(0, 0, -1.0)
                local cm = character_manager()
                local ok = cm and pcall(cm.call, cm, WARP_SIG, me.pc:call("get_ID"), nullable_vec3(pos), nullable_quat(s.rot))
                if ok then say("went to %s", p.name) return end
            end
        end
        say("%s", teleport_to_partner())
    end)
    say("you came to next to your partner")
end

-- die the game's way (game over)
local function die()
    life.down_since, me.down, life.dead, me.dead = nil, false, true, true
    life.dead_t = now() -- (mod39) the "back alive" check waits 5 s
    set_nodeath(false)
    local hp = life.hp
    pcall(hp.call, hp, "set_Invincible", false)
    foes.bypass = true -- not a hit on a shared enemy
    pcall(hp.call, hp, SIG_DAMAGE, 999999, false, true)
    foes.bypass = false
    say("you didn't make it")
end

-- a hit that would kill us (NoDeath keeps 1 HP): down
sdk.hook(M_DAMAGE, function(args)
    if not life.nodeath or life.down_since or sdk.to_int64(args[2]) ~= life.hp_addr then return end
    local cur = life.hp:call("get_CurrentHitPoint") or 0
    if cur - int32(sdk.to_int64(args[3])) <= 0 then life.lethal_t = now() end
end, nil)

-- grabs that include our player
local function grapple_hook(args)
    if me.go == nil then return end
    -- (modified build) every overload is hooked: one whose first argument isn't an object array is left alone
    if not sdk.is_managed_object(args[3]) then return end
    local arr = sdk.to_managed_object(args[3])
    local ok, list = pcall(function() return arr:get_elements() end)
    if not ok then return end
    local mine, others = false, {}
    local my_addr = me.go:get_address()
    for _, g in ipairs(list) do
        local a = g:get_address()
        if a == my_addr then mine = true else others[a] = true end
    end
    if mine then
        life.grab = { ctl = sdk.to_managed_object(args[2]), enemies = others, since = now() }
        if life.down_since then life.end_grab = true end
    end
end
for _, m in ipairs(T_GRAPPLE:get_methods()) do
    local n = m:get_name()
    if n == "requestGrapple" or n == "startGrapple" then sdk.hook(m, grapple_hook, nil) end
end

-- the partner hit an enemy of ours: if it is the one holding us, we're free
me.on_partner_hit = function(e)
    local g = life.grab
    if g == nil then return end
    local ctl = spawn_control(e)
    local go = ctl and ctl:call("getSpawnInstance")
    if go and g.enemies[go:get_address()] then
        life.end_grab = true
        life.stats.rescues = life.stats.rescues + 1
    end
end

ext.life_ctrl = function(from, kind, data)
    if kind == MSG.REVIVE then
        if life.down_since then get_up(now(), 0.35) end
    elseif kind == MSG.RESCUE then
        if life.grab then
            life.end_grab = true
            life.stats.rescues = life.stats.rescues + 1
        end
    end
end

-- before the player's update: keep NoDeath / restrictions right, notice going down
ext.life_tick = function(t_now)
    local hp = me.pc and me.pc:call("get_HitPoint")
    local addr = hp and hp:get_address() or 0
    if addr ~= life.hp_addr then -- a new player object (load, chapter, game over)
        -- (mod41) back after our death (a retry from a checkpoint): the enemies come back with the world,
        -- the partner's kills kept in the file would kill them again on sight
        if life.dead and hp ~= nil and foes.dead_clear then pcall(foes.dead_clear) end
        -- (mod41) the same HitPoint can come back (a retry): our no-death / invincibility off on it, or a
        -- player who was down stayed unkillable (set_nodeath(false) skipped it: "already off")
        if hp ~= nil then
            pcall(function() hp:call("get_NoDeath"):call("clear(System.String)", LABEL) end)
            if me.down then pcall(hp.call, hp, "set_Invincible", false) end
        end
        life.hp, life.hp_addr, life.nodeath, life.dead, me.dead = hp, addr, false, false, false
        life.down_since, life.grab, life.end_grab, me.down, me.grabbed = nil, nil, false, false, false
    end
    -- (mod39) the same player brought back (a retry on the same object): not dead any more
    if hp and life.dead and not hp:call("get_IsDead") and (hp:call("get_CurrentHitPoint") or 0) > 0
        and t_now - (life.dead_t or -100) > 5 then
        life.dead, me.dead = false, false
    end
    if hp == nil or life.dead then return end
    if hp:call("get_IsDead") or (life.down_since == nil and (hp:call("get_CurrentHitPoint") or 0) <= 0) then
        life.dead, me.down, me.dead = true, false, true -- died some other way (a fall, a scripted death)
        life.dead_t = t_now
        set_nodeath(false)
        return
    end
    local ph = partners_here()
    local stand_p = standing_partner(ph)
    if life.down_since == nil then
        set_nodeath(#ph > 0 and cfg.revive and world_shared())
        if life.nodeath and (hp:call("get_CurrentHitPoint") or 0) <= 1 and t_now - life.lethal_t < 2 then
            go_down(t_now)
        end
        if life.invincible_until > 0 and t_now >= life.invincible_until then
            life.invincible_until = 0
            pcall(hp.call, hp, "set_Invincible", false)
        end
    else
        local u = me.pc:call("get_CharacterUpdaterBase")
        local core = u and u:call("get_RestrictBlackboardCore")
        local unit = core and core:get_field("<Unit>k__BackingField")
        if unit then pcall(unit.call, unit, "requestRestrictionAction", RESTRICT_DOWN) end
        if #ph > 0 then life.alone_since = nil else life.alone_since = life.alone_since or t_now end
        if #ph > 0 and stand_p == nil then -- every partner in chapter is down or dead: nobody to get us up
            life.both_since = life.both_since or t_now
        else
            life.both_since = nil
        end
        if cfg.respawn_at_partner and stand_p ~= nil and t_now - life.down_since > life.come_to_after then
            life.come_to(t_now)
        elseif life.alone_since and t_now - life.alone_since > PARTNER_GONE and t_now - life.down_since <= BLEED_OUT then
            -- (mod43) the partner gone (disconnected, a load screen): we get up with a little health instead
            -- of a game over (it reloaded the host's last save: progress lost for both)
            get_up(t_now, 0.35)
            say("your partner is gone: you got up on your own")
        elseif t_now - life.down_since > BLEED_OUT or (life.both_since and t_now - life.both_since > 3) then
            die()
        end
    end
    if life.grab and not life.grab.ctl:call("get_IsPlaying") then life.grab, life.end_grab = nil, false end
    me.grabbed = life.grab ~= nil

    -- helping any downed/grabbed partner: hold Interact next to nearest downed teammate, melee next to grabbed
    life.revive_for = nil
    local want_icon, icon_pos, icon_rate, icon_near = false, nil, 0, false
    if #ph > 0 and me.go and not life.down_since then
        local mp = my_pos()
        local common = me.pc:call("get_Common")
        local best_down, best_dd, best_pp = nil, 99, nil
        for _, p in ipairs(ph) do
            local pp = partner_pos(p)
            local d = pp and mp and (pp - mp):length() or 99
            if p.flags and p.flags & FLAG_DOWN ~= 0 and d < best_dd then
                best_down, best_dd, best_pp = p, d, pp
            end
            if p.flags and p.flags & FLAG_GRABBED ~= 0 and d <= RESCUE_RANGE and common and common:call("get_IsMeleeAttack") and t_now - life.rescue_t > 1 then
                life.rescue_t = t_now
                send_ctrl(string.pack("<B", MSG.RESCUE), p.id)
            end
        end
        if best_down and best_pp then
            if best_dd <= 12 and not (in_cutscene and in_cutscene()) then
                want_icon = true
                icon_pos = best_pp + Vector3f.new(0, 0.75, 0)
                icon_near = best_dd <= REVIVE_RANGE
            end
            if best_dd <= REVIVE_RANGE and holding_interact() then
                if life.revive_target_id ~= best_down.id then life.revive_t = 0 end
                life.revive_target_id = best_down.id
                life.revive_t = life.revive_t + (t_now - (life.revive_last or t_now))
                life.revive_for = best_down
                icon_rate = math.min(1.0, life.revive_t / REVIVE_TIME)
                if life.revive_t >= REVIVE_TIME then
                    life.revive_t = 0
                    life.revive_target_id = nil
                    send_ctrl(string.pack("<B", MSG.REVIVE), best_down.id)
                    want_icon = false
                end
            else
                life.revive_t, life.revive_target_id = 0, nil
            end
        else
            life.revive_t, life.revive_target_id = 0, nil
        end
    else
        life.revive_t, life.revive_target_id = 0, nil
    end
    life.revive_next = { want = want_icon, pos = icon_pos, rate = icon_rate, near = icon_near }
    life.revive_last = t_now
end

-- inside the game's GUI update: end a grab & update native GuiInteractIcon
ext.life_gui = function()
    if life.ic_stale then -- (mod41)
        local st_h = life.ic_stale
        life.ic_stale = nil
        pcall(function()
            local vc = sdk.get_managed_singleton("app.GuiManager"):call("get_InteractIcon"):call("get_ViewController")
            vc:call("close(app.GuiInteractIconHandle)", st_h)
        end)
    end
    if life.end_grab and life.grab then
        life.end_grab = false
        pcall(life.grab.ctl.call, life.grab.ctl, "forceEndGrapple(System.Boolean)", false)
    end
    local rn = life.revive_next
    local gm = sdk.get_managed_singleton("app.GuiManager")
    local ic = gm and gm:call("get_InteractIcon")
    if not (me.go ~= nil and rn and rn.want and rn.pos and ic) then
        if life.ic_handle then
            local vc = ic and ic:call("get_ViewController")
            if vc then pcall(vc.call, vc, "close(app.GuiInteractIconHandle)", life.ic_handle) end
            life.ic_handle = nil
        end
        return
    end
    if life.ic_open == nil then
        life.ic_open = sdk.create_instance("app.GuiInteractIconOpenSetting"):add_ref()
        life.ic_set = sdk.create_instance("app.GuiInteractIconSetting"):add_ref()
        local T_GID = sdk.find_type_definition("app.GuiInteractIconGuideID")
        local gf = T_GID and (T_GID:get_field("ID043") or T_GID:get_field("Carry") or T_GID:get_field("Pickup"))
        local g_val = gf and gf:get_data(nil)
        life.ic_set:call("set_GroupID", REVIVE_GROUP_ID)
        life.ic_set:call("set_InputCommand", REVIVE_CMD_ID)
        life.ic_set:call("set_HoldGaugeEnable", true)
        if g_val then pcall(life.ic_set.call, life.ic_set, "set_GuideID", g_val) end
        pcall(life.ic_set.call, life.ic_set, "set_LayoutType", 1)
        life.ic_open:call("set_Setting", life.ic_set)
        life.ic_open:call("set_IsMulti", false)
        life.ic_open:call("set_IsAutoClose", false)
    end
    if life.ic_vpos == nil then
        local t_vp = sdk.find_type_definition("via.Position")
        if t_vp then life.ic_vpos = ValueType.new(t_vp) end
    end
    if life.ic_vpos then
        life.ic_vpos:set_field("x", rn.pos.x)
        life.ic_vpos:set_field("y", rn.pos.y)
        life.ic_vpos:set_field("z", rn.pos.z)
        pcall(life.ic_set.call, life.ic_set, "set_Position", life.ic_vpos)
    end
    life.ic_set:call("set_IconState", rn.near and 1 or 0)
    life.ic_set:call("set_HoldGaugeRate", rn.rate or 0)
    if life.ic_handle == nil then
        local ok, h = pcall(ic.call, ic, "open(app.GuiInteractIconOpenSetting)", life.ic_open)
        if ok and h then life.ic_handle = h end
    else
        pcall(life.ic_handle.call, life.ic_handle, "applySetting(app.GuiInteractIconSetting)", life.ic_set)
    end
end

ext.life_draw = function()
    local cx = 960
    if life.down_since and not life.dead then
        local come = cfg.respawn_at_partner
        local left = math.max(0, math.ceil((come and life.come_to_after or BLEED_OUT) - (now() - life.down_since)))
        local msg = come and string.format("Downed — partner can hold Interact to help you up (%d s)", left)
            or string.format("Downed — partner can help you up (%d s)", left)
        draw.text(msg, cx - #msg * 3.5, 520, 0xFF4040FF)
    end
    local incap_y = 560
    for _, p in pairs(peers) do
        local pup = p.puppet
        local hpos = pup and pup.state == "ready" and pup:head_position()
        local sp = hpos and draw.world_to_screen(hpos + Vector3f.new(0, 0.6, 0))
        if p.flags and p.flags & FLAG_GRABBED ~= 0 then
            local msg = string.format("%s is grabbed", p.name)
            if sp then draw.text(msg, sp.x - #msg * 3.5, sp.y, 0xFF40A0FF) end
        elseif p.flags and p.flags & 1024 ~= 0 then
            local msg = string.format("%s is incapacitated", p.name)
            draw.text(msg, cx - #msg * 3.5, incap_y, 0xFF4040FF)
            incap_y = incap_y + 24
        end
    end
end
end)()


local function set_loopback(v)
    loopback = v
    if net then net.set_loopback(v, cfg.loopback_delay_ms) end
    if not v then drop_peer(LOOPBACK_ID) else announce(LOOPBACK_ID) end
end

local function sync_members(st, t_now)
    -- (mod43) a partner back after a gap: messages Steam dropped meanwhile are covered by sending this
    -- chapter again (story forward only, gimmicks, box, dead enemies, who runs which enemy)
    if st.is_host then
        for id, p in pairs(peers) do
            if p.gap_back and id ~= LOOPBACK_ID and now() - ((story.full_sync_t or {})[id] or -100) < 5 then
                p.gap_back = nil -- (mod46) back from the load screen: just sent (it went out twice, 1434 gimmicks each)
            elseif p.gap_back and id ~= LOOPBACK_ID then
                p.gap_back = nil
                if ext.on_peer_left then pcall(ext.on_peer_left, id) end
                foes.next_full_owners = 0
                say("%s is back after a gap: sending them this chapter again", p.name or id)
            end
        end
    end
    local ids = {}
    for _, m in ipairs(st.members or {}) do
        if m.id ~= st.me then ids[#ids + 1] = m.id end
    end
    table.sort(ids)
    local key = table.concat(ids, ",")
    if key ~= session.last_members then
        session.last_members = key
        local present = {}
        for _, id in ipairs(ids) do present[id] = true end
        for id in pairs(peers) do
            if id ~= LOOPBACK_ID and not present[id] then drop_peer(id) end
        end
        for _, m in ipairs(st.members or {}) do
            if m.id ~= st.me then peer(m.id).name = m.name end
        end
        if #ids > 0 then announce() end
    end
    if t_now >= session.next_ping then
        session.next_ping = t_now + 2
        send_ctrl(string.pack("<Bd", MSG_PING, t_now))
    end
    if story.scene_tick and #ids > 0 then pcall(story.scene_tick, t_now) end
end

-- Direct connection (no Steam): LAN, Radmin VPN, Hamachi, ZeroTier or a forwarded UDP port. The host
-- listens on cfg.direct_port and everyone else joins its address; the plugin passes messages between
-- guests through the host. A direct session's "lobby ID" is the host's address packed in a number,
-- so reconnecting works the same way.
ext.host_direct = function()
    if not (net and net.direct_host) then return false, "re9coop_net.dll is too old for direct connections (needs 0.4.0)" end
    session.left, session.rj = false, nil
    local ok = net.direct_host(cfg.direct_port, cfg.direct_name)
    local st = net.status()
    if ok then return true, "hosting a direct session at " .. tostring(st.direct_addr) .. " (UDP port " .. cfg.direct_port .. ")" end
    return false, "couldn't host: " .. tostring(st.error)
end
-- text: "26.1.2.3", "26.1.2.3:27450", or a lobby ID (Steam's or a direct host's)
ext.join_any = function(text)
    if net == nil or type(text) ~= "string" then return false end
    text = text:match("^%s*(.-)%s*$")
    if text:match("^%d+%.%d+%.%d+%.%d+$") or text:match("^%d+%.%d+%.%d+%.%d+:%d+$") then
        if not net.direct_join then return false end
        session.left, session.rj = false, nil
        cfg.direct_addr = text
        save_cfg()
        return net.direct_join(text, cfg.direct_name)
    end
    if text:match("^%d+$") then
        session.left, session.rj = false, nil
        return net.join(text)
    end
    return false
end
-- (mod56) into a friend's session (f: an entry of net.friends()), or a lobby alone (a Steam invite). One refusal
-- or an old lobby number ended it; now it's tried again for a minute, with the lobby the friend has by then.
ext.join_friend = function(f)
    if net == nil then return false end
    session.left, session.rj = false, nil
    session.want = { id = f.id, name = f.name or "your friend", lobby = f.lobby, till = now() + 60, next = now() + 4, n = 1 }
    say("joining %s...", session.want.name)
    return net.join(f.lobby)
end
ext.join_tick = function(st, t, busy)
    local w = session.want
    if w then
        if st.state == "in_lobby" or session.left then
            session.want = nil
        elseif not busy and t >= w.next then
            if t > w.till then
                session.want = nil
                say("couldn't join %s: %s", w.name, (st.error or "") ~= "" and tostring(st.error) or "no answer")
                return
            end
            for _, f in ipairs(w.id and net.friends() or {}) do
                if f.id == w.id and f.lobby ~= "" then w.lobby = f.lobby end
            end
            w.n, w.next = w.n + 1, t + 4
            say("joining %s: try %d", w.name, w.n)
            net.join(w.lobby)
        end
        return
    end
    -- a host we've played with before has a session open and we stand at the main menu: in. Not for whoever was the
    -- host last time, nor after pressing Leave; after the host ended it, only into a new one.
    local at_title = me.go == nil and ext.fresh and ext.fresh.title and not ext.fresh.active and ext.fresh.phase == nil
    if not at_title then session.title_since = nil return end
    session.title_since = session.title_since or t
    if not cfg.auto_join or not cfg.fresh_join or cfg.last_was_host or busy or session.rj or st.state == "in_lobby"
        or (session.left and not session.ended) or _G.re9coop_test_no_rejoin
        or t - session.title_since < 2 or t < (session.next_auto or 0) then return end
    session.next_auto = t + 4
    for _, f in ipairs(net.friends() or {}) do
        if f.lobby ~= "" and f.lobby ~= session.ended then
            for _, k in ipairs(cfg.partners) do
                if k.id == f.id then
                    say("%s has a session open", f.name)
                    ext.join_friend(f)
                    return
                end
            end
        end
    end
end
ext.remember_host = function(id, name)
    for _, k in ipairs(cfg.partners) do
        if k.id == id then return end
    end
    table.insert(cfg.partners, 1, { id = id, name = name or "" })
    while #cfg.partners > 10 do table.remove(cfg.partners) end
    save_cfg()
end
if #cfg.partners == 0 and cfg.last_host ~= "" and not cfg.last_was_host and not cfg.last_direct then
    ext.remember_host(cfg.last_host) -- the one from before this version
end

-- this PC's addresses for the others to join (VPN ones first), looked up every 10 s
ext.direct_addrs = function()
    local t = os.clock()
    if ext.addr_cache == nil or t - (ext.addr_cache_t or 0) > 10 then
        ext.addr_cache_t = t
        ext.addr_cache = (net and net.direct_addresses) and net.direct_addresses() or {}
    end
    return ext.addr_cache
end

local function tick_session(t_now)
    if net == nil then return end
    local st = net.status()
    session.status = st
    -- Log Steam relay / P2P connection state transitions so any connection failure is visible in the log.
    if st.relay_avail and st.relay_avail ~= 0 and st.relay_avail ~= session.relay_avail then
        session.relay_avail = st.relay_avail
        local rnames = { [100] = "Current", [3] = "Attempting", [2] = "Waiting", [1] = "NeverTried", [-10] = "Retrying", [-100] = "Previously", [-101] = "Failed", [-102] = "CannotTry" }
        say("Steam relay: %s (%d)%s", rnames[st.relay_avail] or "?", st.relay_avail, (st.relay_msg and st.relay_msg ~= "") and (" - " .. st.relay_msg) or "")
    end
    if st.session_fail and st.session_fail ~= "" and st.session_fail ~= session.session_fail then
        session.session_fail = st.session_fail
        say("Steam P2P session failed: %s", st.session_fail)
    end
    if st.send_fail and st.send_fail > (session.send_fail or 0) and (t_now >= (session.next_fail_log or 0)) then
        session.send_fail = st.send_fail
        session.next_fail_log = t_now + 5
        say("Steam send refused (%d total, last EResult %d)", st.send_fail, st.last_send_err or 0)
    end
    -- (mod43) the host's game gone (crash, connection lost, Leave): Steam makes us the lobby's owner. We
    -- took that as being the host: our world became the one that counts, our id was saved as the last
    -- host, and we sat in the abandoned lobby while the host came back in a new one - never together
    -- again. Now: the session is left (not "Leave": reconnecting looks for the real host, 15 minutes),
    -- nothing of it is saved as ours. A host that pressed Leave ends it.
    if st.state == "in_lobby" and not st.direct then
        if not st.is_host and st.owner ~= "" and st.owner ~= st.me then
            session.guest_of = { id = st.owner, lobby = st.lobby }
        elseif st.is_host and session.guest_of and session.guest_of.lobby == st.lobby and session.guest_of.id ~= st.me then
            local hid = session.guest_of.id
            session.guest_of, session.last_owner = nil, nil
            local bye = ext.last_bye
            if bye and bye.id == hid and now() - bye.t < 30 then
                session.left, session.ended = true, st.lobby
                say("the host ended the co-op session")
            else
                session.host_lost = { id = hid, t = t_now }
                say("the host's game left the session: you are NOT the host now - waiting for it to come back")
            end
            net.leave()
            return
        end
    end
    if st.state == "in_lobby" then
        if st.owner ~= "" and st.owner ~= session.last_owner then
            session.last_owner = st.owner
            say("lobby %s: host is %s%s", st.lobby, st.owner, st.is_host and " (you)" or "")
        end
        if session.host_lost and not st.is_host and st.owner ~= "" then -- (mod43) together again
            if st.owner == session.host_lost.id then say("back with the host: its world counts again") end
            session.host_lost = nil
        end
        session.conn_states = session.conn_states or {}
        local cnames = { [0] = "None", [1] = "Connecting", [2] = "FindingRoute", [3] = "Connected", [4] = "ClosedByPeer", [5] = "ProblemDetectedLocally" }
        for _, m in ipairs(st.members or {}) do
            if m.id ~= st.me then
                local cs = m.conn_state or 0
                if cs ~= 0 and cs ~= session.conn_states[m.id] then
                    session.conn_states[m.id] = cs
                    local extra = cs == 3 and string.format(" (%s, %d ms)", m.relayed and "relayed" or "direct", m.ping or -1)
                        or ((m.conn_end and m.conn_end ~= 0) and string.format(" (end=%d %s)", m.conn_end, m.conn_debug or "") or "")
                    say("P2P with %s: %s%s", m.name ~= "" and m.name or m.id, cnames[cs] or tostring(cs), extra)
                end
            end
        end
        sync_members(st, t_now)
    else
        session.last_owner = nil
        session.conn_states = nil
        if session.last_members ~= "" then
            session.last_members = ""
            for id in pairs(peers) do if id ~= LOOPBACK_ID then drop_peer(id) end end
        end
    end
    if t_now >= session.next_join_poll then
        session.next_join_poll = t_now + 1
        local lobby = net.pending_join()
        if lobby then
            say("joining lobby %s from a Steam invite", lobby)
            ext.join_friend({ lobby = lobby, name = "the lobby you were invited to" })
        end
    end
    -- Reconnecting: a session that drops without "Leave" (a Steam hiccup) is picked up again for 3
    -- minutes: the guest tries its lobby and the host's lobby as Steam friends list it; the host hosts
    -- again. The last session is kept in the config, so a game restarted after a crash does the same
    -- (the guest within 30 minutes, the host within 10).
    local busy = st.state == "creating" or st.state == "joining"
    if st.state == "in_lobby" then
        if st.owner ~= "" and (cfg.last_host ~= st.owner or cfg.last_lobby ~= st.lobby or os.time() - cfg.last_t > 300
            or cfg.last_direct ~= (st.direct == true)) then
            cfg.last_host, cfg.last_lobby, cfg.last_was_host, cfg.last_t = st.owner, st.lobby, st.is_host, os.time()
            cfg.last_direct = st.direct == true
            save_cfg()
        end
        session.was_in, session.rj, session.left, session.ended = true, nil, false, nil
        if not st.is_host and not st.direct and st.owner ~= "" and st.owner ~= st.me and session.known ~= st.owner then
            session.known = st.owner
            local nm
            for _, m in ipairs(st.members or {}) do if m.id == st.owner then nm = m.name end end
            ext.remember_host(st.owner, nm)
        end
    elseif session.was_in and not busy then
        session.was_in = false
        if cfg.auto_rejoin and not session.left then
            -- (mod43) a lost host gets 15 minutes (time to restart its game)
            session.rj = { till = t_now + (session.host_lost and 900 or 180), next = t_now + 2, tries = 0 }
            say("the co-op session dropped: reconnecting...")
        end
    elseif session.rj == nil and not session.started and cfg.auto_rejoin and cfg.last_host ~= ""
        and ((me.go ~= nil and not (cfg.fresh_join and not cfg.last_was_host))
            or (not cfg.last_was_host and cfg.fresh_join and ext.fresh and ext.fresh.title))
        and not _G.re9coop_test_no_rejoin then -- (dev bridge: tests never pick an old session up)
        session.started = true
        local age = os.time() - cfg.last_t
        if age < (cfg.last_was_host and (cfg.auto_host and 86400 or 600) or 1800) then
            session.rj = { till = t_now + 180, next = t_now + 2, tries = 0 }
            say(cfg.last_was_host and "hosting your co-op session again (Leave to stop)" or "looking for your partner's co-op session...")
        end
    end
    ext.join_tick(st, t_now, busy)
    local rj = session.rj
    if rj and st.state ~= "in_lobby" and not busy and t_now >= rj.next then
        if t_now > rj.till then
            session.rj = nil
            say("couldn't reconnect: host or join from the menu")
        else
            rj.next, rj.tries = t_now + 6, rj.tries + 1
            if cfg.last_was_host then
                if cfg.last_direct and net.direct_host then
                    net.direct_host(cfg.direct_port, cfg.direct_name)
                else
                    net.host(ext.MAX_PLAYERS or 4, cfg.public_lobby and 2 or 1)
                end
            else
                local target
                if cfg.last_direct then
                    target = cfg.last_lobby ~= "" and cfg.last_lobby or nil
                else
                    for _, f in ipairs(net.friends() or {}) do
                        if f.id == cfg.last_host and f.lobby ~= "" then target = f.lobby end
                    end
                    if target == nil and rj.tries % 2 == 1 and cfg.last_lobby ~= "" then target = cfg.last_lobby end
                end
                if target then net.join(target) end
            end
        end
    end
end

local function tick_send(t_now)
    if me.go == nil then return end
    if t_now >= me.next_appear_check then
        me.next_appear_check = t_now + 2
        local ok, a = pcall(read_appearance, me.go)
        -- (mod29) in first person the game takes parts off our body (the hands among them) and draws its
        -- own arms: the partner's copy of us had no hands. The parts seen in third person are kept per
        -- character and the missing slots filled from them.
        if ok and a then
            pcall(function()
                local fps = me.pc and me.pc:call("get_IsFPSCharacter") == true
                if me.tps_parts == nil then -- kept in a file too: a player always in first person this session
                    local okr, sr = pcall(fs.read, "re9coop_tps_parts.json")
                    local okj, d = pcall(json.load_string, okr and sr or "")
                    me.tps_parts = (okj and type(d) == "table") and d or {}
                end
                local key = tostring(a.kind) .. "|" .. tostring(a.skel)
                if not fps then
                    local keep = {}
                    for _, pt in ipairs(a.parts) do keep[pt.slot] = pt end
                    local before = json.dump_string(me.tps_parts[key] or {})
                    me.tps_parts[key] = keep
                    if json.dump_string(keep) ~= before then pcall(fs.write, "re9coop_tps_parts.json", json.dump_string(me.tps_parts)) end
                elseif me.tps_parts[key] then
                    local have = {}
                    for _, pt in ipairs(a.parts) do have[pt.slot] = true end
                    for slot, pt in pairs(me.tps_parts[key]) do
                        if not have[slot] then a.parts[#a.parts + 1] = pt end
                    end
                    table.sort(a.parts, function(x, y) return x.slot < y.slot end)
                end
            end)
        end
        if ok then
            local key = appearance_key(a)
            if key ~= me.appear_key then
                me.appear, me.appear_key = a, key
                me.appear_blob = msg_appear(a, me.names)
                send_ctrl(me.appear_blob)
            end
        end
    end
    if t_now >= (me.next_gun_set or 0) then -- (mod40)
        me.next_gun_set = t_now + 1
        me.refresh_gun_set()
    end
    if t_now >= me.next_weapon_check then
        me.next_weapon_check = t_now + 0.25
        local ok, mesh, mat, wgo, pj, px, py, pz, rw, rx, ry, rz = pcall(read_weapon, me.pc, me.go)
        if ok then
            local a = addr(wgo)
            if a ~= me.weapon_go_addr then
                me.weapon_go_addr = a
                -- (mod41) the gun set at once (the fallback shot sound's container lives with its gun)
                me.refresh_gun_set()
                if me.last_gun and not me.is_gun(me.last_gun.gun or 0) then me.last_gun = nil end
                me.weapon_sc = wgo and wgo:call("getComponent(System.Type)", TYPE_SOUND) or nil
                me.weapon_tr = wgo and wgo:call("get_Transform") or nil
            end
            local blob = string.pack("<Bs2s2s1fffffff", MSG_WEAPON, mesh, mat, pj, px, py, pz, rw, rx, ry, rz)
            if blob ~= me.weapon_blob then
                me.weapon_blob = blob
                send_ctrl(blob)
            end
        end
    end
    if #fx_out > 0 then
        local out = fx_out
        fx_out = {}
        for _, blob in ipairs(out) do send_ctrl(blob) end
    end
    if t_now < session.next_send then return end
    session.next_send = t_now + 1 / math.max(1, cfg.send_hz)
    local st = session.status
    if not loopback and (st == nil or st.state ~= "in_lobby" or session.last_members == "") then return end
    local ok, data = pcall(msg_pose, t_now)
    if ok and data and net then
        local n = net.send(data, false, CH_POSE)
        stats.tx, stats.tx_bytes = stats.tx + n, stats.tx_bytes + #data * n
    end
end

-------------------------------------------------------------------------------------------------
-- scene changes
-------------------------------------------------------------------------------------------------
-- Loading a save, the next chapter or a jump all go through LevelFlowManager.requestGameJump (loads
-- also through SaveServiceManager.requestLoad). Right then every object of the old scene still
-- exists: the puppets are destroyed, every index of scene objects (doors, items, gimmicks, triggers,
-- enemies, item boxes) is dropped and the Lua wrappers are collected at once, and the old player
-- object is left alone until the new one shows up. Holding them through the unload corrupted the
-- game's memory (a crash a second later, in its lock-on scan).
-- (modified build) every cache of scene objects outside the five reset functions, emptied without calling
-- into the game (the objects may already be gone)
ext.scene_caches_reset = function()
    local J = ext.gim_joints
    if J then
        J.index, J.cache, J.drive, J.near, J.last, J.moving, J.driven_at = {}, {}, {}, {}, {}, {}, {}
        J.index_t, J.near_t, J.index_chapter = 0, 0, ""
    end
    local npc = ext.npc
    if npc then
        npc.puppets, npc.index, npc.states, npc.nav, npc.owner, npc.mine = {}, {}, {}, {}, {}, {}
        npc.index_t, npc.index_chapter, npc.owner_chapter = 0, "", ""
    end
    if ext.npc_cache then ext.npc_cache.list, ext.npc_cache.t, ext.npc_cache.dbl = {}, 0, {} end
    if ext.ground then ext.ground.cc, ext.ground.cc_go = nil, 0 end
    if ext.life then
        -- (mod41) the scene stays (a re-detect): the icon is closed in the next GUI update, not left up
        if me.redetect_same and not ext.unloading and ext.life.ic_handle then ext.life.ic_stale = ext.life.ic_handle end
        ext.life.ic_handle, ext.life.revive_next = nil, nil
    end
    if ext.elev then ext.elev.reset() end
    if ext.mark_scene then pcall(ext.mark_scene) end
    if ext.lock_props then ext.lock_props.list = nil end
end

local function scene_leaving()
    me.new_world, me.world_t = true, now() -- (mod68) a real load
    ext.unloading = true -- (mod41) the scene's objects are going: nothing is restored on them
    pcall(ext.scene_caches_reset) -- (modified build) also when our player was already gone
    if me.go ~= nil then
        -- (mod41) 15 s (was 60): a jump the game ignored left us frozen for the partner a whole minute
        me.leaving = { addr = me.go_addr, till = now() + 15, joint = me.joints and me.joints[1] and me.joints[1]:get_address() or 0 }
        forget_player() -- on_player_lost: puppets destroyed, enemies / world / gimmicks / story / box reset
    end
    if ext.life then ext.life.hp, ext.life.hp_addr, ext.life.grab = nil, 0, nil end
    if ext.sync_scene then ext.sync_scene() end
    if ext.mark_scene then ext.mark_scene() end
    if ext.charsel_scene_leaving then ext.charsel_scene_leaving() end
    ext.jobs = {} -- the partner's door pushes, pickups and story steps were for the old scene
    ext.unloading = nil
    ext.give_list = nil -- (mod41) read from the old inventory
    collectgarbage("collect")
end
do
    local function on_change() pcall(scene_leaving) end
    local lfm_t = sdk.find_type_definition("app.LevelFlowManager")
    if lfm_t then
        for _, mn in ipairs({ "requestGameJump", "requestReset" }) do
            local m = lfm_t:get_method(mn)
            if m then sdk.hook(m, on_change, nil) end
        end
    end
    for _, m in ipairs(sdk.find_type_definition("app.SaveServiceManager"):get_methods()) do
        local mn = m:get_name()
        if mn == "requestLoad" or mn:match("^requestNewgame") then
            sdk.hook(m, function()
                pcall(ext.host_loads) -- (mod52) before our player is forgotten
                on_change()
            end, nil)
        end
    end
    local tfc_t = sdk.find_type_definition("app.TitleFlowController")
    local m_ng = tfc_t and tfc_t:get_method("onNewGame")
    if m_ng then sdk.hook(m_ng, on_change, nil) end
end

-------------------------------------------------------------------------------------------------
-- frame hooks
-------------------------------------------------------------------------------------------------
-- Before animation: drive the puppets so their parts' JointConstraints pick the pose up this frame.
re.on_pre_application_entry("UpdateBehavior", function()
    if net == nil then return end
    local t_now = now()
    -- (mod61) each part by itself: an error in one (a partner's body, say) stopped all the ones after it, enemies and
    -- getting up included, for as long as it lasted
    local try = ext.try
    try("player error", refresh_player)
    try("session error", tick_session, t_now)
    try("receive error", receive)
    for _, p in pairs(peers) do try("partner error", update_peer, p, t_now) end
    try("enemy update error", enemies_update, t_now)
    if ext.npc then try("NPC update error", ext.npc.tick, t_now) end
    if ext.charsel_tick then try("character error", ext.charsel_tick, t_now) end
    if ext.life_tick then try("down / rescue error", ext.life_tick, t_now) end
    if ext.ground_tick then try("ground error", ext.ground_tick, t_now) end
    if ext.lobby_tick then try("lobby error", ext.lobby_tick, t_now) end
    if t_now - stats.rate_t >= 1 then
        stats.tx_kbps = stats.tx_bytes * 8 / 1000 / math.max(0.001, t_now - stats.rate_t)
        stats.rx_kbps = stats.rx_bytes * 8 / 1000 / math.max(0.001, t_now - stats.rate_t)
        stats.tx_bytes, stats.rx_bytes, stats.rate_t = 0, 0, t_now
    end
end)

-- After animation: read our own final pose and send it.
re.on_application_entry("LateUpdateBehavior", function()
    if net == nil then return end
    local t_now = now()
    local ok, err = pcall(tick_send, t_now)
    if not ok then ext.fault("send error", err) end
    ok, err = pcall(enemies_late, t_now)
    if not ok then ext.fault("enemy error", err) end
    ok, err = pcall(ext.npc.late, t_now)
    if not ok then ext.fault("NPC error", err) end
    ok, err = pcall(world_late, t_now)
    if not ok then ext.fault("world error", err) end
    ok, err = pcall(gimmicks_late, t_now)
    if not ok then ext.fault("gimmick error", err) end
    ok, err = pcall(story_late, t_now)
    if not ok then ext.fault("story error", err) end
    ok, err = pcall(saves.late, t_now)
    if not ok then ext.fault("save error", err) end
    ok, err = pcall(ext.recipes_late, t_now)
    if not ok then ext.fault("recipe error", err) end
    ok, err = pcall(ext.sync_late, t_now)
    if not ok then ext.fault("sync error", err) end
    ok, err = pcall(ext.fresh_late, t_now)
    if not ok then ext.fault("co-op playthrough error", err) end
    ok, err = pcall(ext.check_late, t_now)
    if not ok then ext.fault("sync check error", err) end
    if ext.doors_fix and ext.doors_fix.auto_late then
        ok, err = pcall(ext.doors_fix.auto_late, t_now)
        if not ok then ext.fault("doors error", err) end
    end
    if ext.lock_props then
        ok, err = pcall(ext.lock_props.late, t_now)
        if not ok then ext.fault("lock item error", err) end
    end
    if ext.lobby_late then pcall(ext.lobby_late) end
end)

re.on_frame(function()
    -- partner in another chapter: say where, so the other player can catch up
    for id, p in pairs(peers) do
        if id ~= LOOPBACK_ID and p.chapter ~= "" and me.chapter ~= "" and p.chapter ~= me.chapter then
            local msg = string.format("%s is in %s (you: %s)", p.name, p.chapter, me.chapter)
            draw.text(msg, 960 - #msg * 3.5, 40, 0xFF80E0FF)
        end
    end
    if story and story.follow.target then
        local left = math.max(0, math.ceil(story.follow.at - now()))
        local msg = left > 0 and story.follow.tries == 0 and string.format("Following the host to %s in %d...", story.follow.target, left)
            or string.format("Going to %s...", story.follow.target)
        draw.text(msg, 960 - #msg * 3.5, 60, 0xFF80FFFF)
    end
    if ext.life_draw then pcall(ext.life_draw) end
    if ext.fresh_draw then pcall(ext.fresh_draw) end
    if ext.lobby_draw then pcall(ext.lobby_draw) end
    if ext.lobby_ui then pcall(ext.lobby_ui) end
    if ext.hud_draw then pcall(ext.hud_draw) end
    if ext.mark_draw then
        local ok, err = pcall(ext.mark_draw)
        if not ok then
            ext.fault("marker error", err)
            ext.mark_draw = nil
        end
    end
    if not cfg.nametags then return end
    for _, p in pairs(peers) do
        local pup = p.puppet
        if pup and pup.state == "ready" and pup.visible then
            local hpos = pup:head_position()
            local sp = hpos and draw.world_to_screen(hpos + Vector3f.new(0, 0.35, 0))
            if sp then
                local last = p.snaps[#p.snaps]
                local hp = (last and last.hp_max and last.hp_max > 0) and string.format("  %d%%", math.floor(last.hp * 100 / last.hp_max)) or ""
                local ok_my, my = pcall(function() return me.go and me.go:call("get_Transform"):call("get_Position") end)
                local dist = (ok_my and my) and (hpos - my):length() or 0
                local label = p.name .. hp .. (p.rtt and string.format("  %d ms", math.floor(p.rtt * 1000)) or "")
                    .. (dist > 10 and string.format("  %d m", math.floor(dist + 0.5)) or "")
                draw.text(label, sp.x - #label * 3.5, sp.y, 0xFFFFFFFF)
            end
        end
    end
end)

re.on_script_reset(function()
    if ext.lobby_reset then pcall(ext.lobby_reset) end
    pcall(enemies_reset, me.go ~= nil)
    for id in pairs(peers) do
        local p = peers[id]
        if p.puppet then p.puppet:destroy() end
    end
    peers = {}
    if net then
        send_ctrl(string.pack("<B", MSG_BYE))
        net.set_loopback(false, 0)
    end
end)

-------------------------------------------------------------------------------------------------
-- character selection (Leon / Grace in any chapter)
-------------------------------------------------------------------------------------------------
;(function()
local PRESETS = {
    cp_A000 = { label = "Leon", model = 100, preset = 3, unit_type = "app.PlayerContextUnit_Cp_A0",
        data_type = "app.structure.Cp_A0Data", getter = "get_Cp_A0Unit", setter = "set_Cp_A0Unit",
        d_getter = "get_Cp_A0Data", d_setter = "set_Cp_A0Data", donors = { "Chap4_00", "Chap4_10" } },
    cp_A100 = { label = "Grace", model = 200, preset = 2, unit_type = "app.PlayerContextUnit_Cp_A1",
        data_type = "app.structure.Cp_A1Data", getter = "get_Cp_A1Unit", setter = "set_Cp_A1Unit",
        d_getter = "get_Cp_A1Data", d_setter = "set_Cp_A1Data", donors = { "Chap3_02", "Chap1_01" } },
}
local cs = {
    story_kind = nil, real_chapter = nil, co = nil, target = nil,
    swapping = false, auto_tried = 0, status = "",
}
ext.charsel = cs

local function is_swapped()
    return cs.story_kind ~= nil and me.go ~= nil and me.kind ~= "" and me.kind ~= "?" and me.kind ~= cs.story_kind
end
cs.is_swapped = is_swapped
me.charsel_swapped = is_swapped

ext.should_block_game_save = function()
    if ext.fresh and ext.fresh.active then return true, "fresh" end
    if is_swapped() then return true, "swapped" end
    return false, nil
end

ext.charsel_chapter = function(fchap)
    -- (mod39) the story's chapter only while our character is swapped (its folder is the swap's). Always
    -- returned, a player folder different from the first one seen re-detected our player every 0.5 s:
    -- the partner's copy rebuilt (flicker), enemies / doors / story reset and the whole world re-sent.
    if is_swapped() and cs.real_chapter and cs.real_chapter ~= "" then return cs.real_chapter end
    return fchap
end
me.charsel_chapter = ext.charsel_chapter

ext.charsel_on_player = function(m)
    if not cs.swapping and (cs.story_kind == nil or cs.real_chapter == nil) and m.kind ~= "" and m.kind ~= "?" then
        cs.story_kind = m.kind
        cs.real_chapter = m.chapter
    elseif not cs.swapping and not is_swapped() and m.chapter ~= "" then
        cs.real_chapter = m.chapter -- (mod39) kept current while not swapped
    end
end
me.charsel_on_player = ext.charsel_on_player

ext.charsel_scene_leaving = function()
    cs.co, cs.swapping = nil, false
    cs.story_kind, cs.real_chapter, cs.auto_tried, cs.persp_applied, cs.status = nil, nil, 0, nil, ""
end

local function make_montage(m, p)
    local mt = ValueType.new(sdk.find_type_definition("app.MontageID"))
    mt:set_field("<ModelID>k__BackingField", m)
    mt:set_field("<PresetID>k__BackingField", p)
    return mt
end

local function activate_donor(go, donors)
    local f = go:call("get_Folder")
    while f and f:call("get_Name") ~= "MainGame" do f = f:call("get_Parent") end
    if f == nil then return false end
    for _, dname in ipairs(donors) do
        local c = f:call("get_Child")
        local chap
        while c do
            if c:call("get_Name") == dname then chap = c break end
            c = c:call("get_Next")
        end
        if chap then
            chap:call("set_Standby", true)
            chap:call("activate")
            local pool
            for _ = 1, 60 do
                coroutine.yield()
                local sc = chap:call("get_Child")
                while sc do
                    if sc:call("get_Name") == (dname .. "_CharacterPool") then pool = sc break end
                    sc = sc:call("get_Next")
                end
                if pool then break end
            end
            if pool then
                pool:call("set_Standby", true)
                pool:call("activate")
                for _ = 1, 10 do coroutine.yield() end
                return true
            end
        end
    end
    return false
end

local function lift_item_bans()
    local im = sdk.get_managed_singleton("app.ItemManager")
    local cat = im and im:get_field("_ItemCatalog")
    local d = cat and cat:get_field("_Dict")
    if d == nil then return end
    local n = d:get_field("_count") or 0
    for i, e in ipairs(elements(d:get_field("_entries")) or {}) do
        if i > n then break end
        if (e:get_field("hashCode") or -1) >= 0 then
            local mi = e:get_field("value")
            local item = mi and mi:get_field("_Value")
            if item then
                local ok_ig, ig = pcall(item.get_field, item, "_IgnoreContainInventories")
                if ok_ig and ig then pcall(ig.call, ig, "Clear") end
            end
        end
    end
end
ext.lift_item_bans = lift_item_bans

local function link_by_id(cm, id_s)
    local coord = cm:call("get_LinkCoordinator")
    local links = coord and coord:call("get_CharacterLinkInfoList")
    local sz = links and links:get_field("_size") or 0
    local items = links and links:get_field("_items")
    for i = 0, sz - 1 do
        local l = items:GetValue(i)
        local cid = l and l:call("get_ContextID")
        if cid and cid:call("ToString") == id_s then return l end
    end
end

local function run_swap(target_kind)
    local spec = PRESETS[target_kind]
    if spec == nil or me.go == nil or me.pc == nil then cs.swapping = false return end
    local cm = sdk.get_managed_singleton("app.CharacterManager")
    local kt = sdk.find_type_definition("app.CharacterKindID")
    local kind_f = kt and kt:get_field(target_kind)
    local kind_obj = kind_f and kind_f:get_data(nil)
    if cm == nil or kind_obj == nil then cs.swapping = false cs.status = "character type unavailable" return end

    local pc, go = me.pc, me.go
    if cs.story_kind == nil then cs.story_kind = me.kind end
    if cs.real_chapter == nil or cs.real_chapter == "" then cs.real_chapter = me.chapter end
    local id = pc:call("get_ID")
    local id_s = id:call("ToString")
    local tr = go:call("get_Transform")
    local pos, rot = tr:call("get_Position"), tr:call("get_Rotation")

    local orig_eq = go:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment"))
    local orig_inv = orig_eq and orig_eq:get_field("_Inventory") or nil
    if orig_inv then orig_inv:add_ref() end
    local orig_wids, orig_equip_wid = {}, nil
    if orig_eq then
        local ok_ew, ew = pcall(orig_eq.call, orig_eq, "get_EquipWeaponID")
        if ok_ew and ew then orig_equip_wid = ew end
        local ws = orig_eq:call("getWeapons")
        for _, w in ipairs(ws and elements(ws) or {}) do
            local okw, wid = pcall(w.call, w, "get_WeaponID")
            if okw and wid then orig_wids[#orig_wids + 1] = wid end
        end
    end
    local fl_bits = 0
    if me.flashlight then
        local bb = me.flashlight:get_field("_OwnerLightBlackboardUnit")
        if bb then
            if pcall(bb.call, bb, "get_HasFlashLight") and bb:call("get_HasFlashLight") then fl_bits = fl_bits | 1 end
            if pcall(bb.call, bb, "get_HasLighter") and bb:call("get_HasLighter") then fl_bits = fl_bits | 2 end
        end
    end

    local l0 = link_by_id(cm, id_s)
    local seed = l0 and l0:read_dword(0x38) or 0
    local purpose = l0 and l0:read_dword(0x3c) or 0

    cs.status = "loading " .. spec.label .. "..."
    activate_donor(go, spec.donors)
    pcall(lift_item_bans)

    local mm = cm:call("get_MontageManager")
    local mont = make_montage(spec.model, spec.preset)
    if mm then
        pcall(mm.call, mm, "addRef(app.CharacterKindID, app.MontageID)", kind_obj, mont)
        local t0 = os.clock()
        while mm:call("isLoading") and os.clock() - t0 < 15 do coroutine.yield() end
        for _ = 1, 5 do coroutine.yield() end
    end

    cm:call("requestSuspend", id, false)
    local t0 = os.clock()
    while (link_by_id(cm, id_s) ~= nil or pc:call("get_Updater") ~= nil) and os.clock() - t0 < 10 do
        coroutine.yield()
    end
    if pc:call("get_Updater") ~= nil then cs.status = "swap failed (suspend)" cs.swapping = false return end

    local unit = pc:call(spec.getter)
    if not unit then
        unit = sdk.create_instance(spec.unit_type, true):add_ref()
        unit:call(".ctor")
        pc:call(spec.setter, unit)
    end
    if not unit:call(spec.d_getter) then
        local d = sdk.create_instance(spec.data_type, true):add_ref()
        d:call(".ctor")
        unit:call(spec.d_setter, d)
    end
    pc:call("get_ContextUnitArray"):call("SetValue(System.Object, System.Int32)", unit, 3)
    pc:call("set_KindID(app.CharacterKindID)", kind_obj)

    cm:call("requestSpawn", id, kind_obj, mont, seed, false, purpose)
    t0 = os.clock()
    local up
    while os.clock() - t0 < 15 do
        coroutine.yield()
        local l = link_by_id(cm, id_s)
        up = pc:call("get_Updater")
        if l and l:read_dword(0x40) == 3 and up then break end
    end
    if not up then cs.status = "swap failed (spawn)" cs.swapping = false return end

    local ngo = up:call("get_GameObject")
    pcall(cm.call, cm, "set_PlayerContextFast", pc)
    pcall(function()
        local c = cm:call("get_SwitchPlayerControlChecker")
        c:call("set_PrevActivePlayerID(app.ContextID)", c:call("get_ActivePlayerID"))
        c:call("set_ActivePlayerID(app.ContextID)", id)
        c:call("set_ChangeActivePlayerTrigger(System.Boolean)", true)
    end)
    pcall(up.call, up, "setInputControl")
    local drv = up:get_field("<InputDriver>k__BackingField")
    if drv then drv:set_field("<IsEnable>k__BackingField", true) end
    local ts = sdk.get_managed_singleton("app.CameraSystem"):call("get_TargetSubSystem")
    if ts then pcall(ts.call, ts, "registerCameraTargetObject(via.GameObject)", ngo) end

    local T_NQ = sdk.find_type_definition("System.Nullable`1<via.Quaternion>")
    local nv = ValueType.new(T_NV3); nv:write_byte(0, 1); nv:write_float(16, pos.x); nv:write_float(20, pos.y); nv:write_float(24, pos.z)
    local nq = ValueType.new(T_NQ); nq:write_byte(0, 1); nq:write_float(16, rot.x); nq:write_float(20, rot.y); nq:write_float(24, rot.z); nq:write_float(28, rot.w)
    pcall(cm.call, cm, "requestWarp(app.ContextID, System.Nullable`1<via.vec3>, System.Nullable`1<via.Quaternion>)", id, nv, nq)

    coroutine.yield()
    local view = ngo:call("getComponent(System.Type)", sdk.typeof("app.SwitchPlayerView"))
    if view then view:set_field("_SelfInitTrigger", true) end
    t0 = os.clock()
    local asked = false
    while os.clock() - t0 < 6 do
        coroutine.yield()
        local hub = up:get_field("UpdateUnitHub")
        local fsm = ngo:call("getComponent(System.Type)", sdk.typeof("via.motion.MotionFsm2"))
        local lay = fsm and fsm:call("getLayer(System.UInt32)", 0)
        local res = lay and lay:call("get_MotionFsm2Resource")
        if hub and hub:get_field("<Active>k__BackingField") and res then break end
        if not asked and os.clock() - t0 > 0.25 then
            asked = true
            pcall(function() cm:call("get_SwitchPlayerViewChecker"):call("switchProc") end)
        end
    end

    for _ = 1, 5 do coroutine.yield() end
    if fl_bits ~= 0 and me.flashlight then
        local bb = me.flashlight:get_field("_OwnerLightBlackboardUnit")
        if bb then
            if fl_bits & 1 ~= 0 then
                pcall(bb.call, bb, "set_HasFlashLight", true)
                pcall(bb.call, bb, "set_IsSelfControlFlashLight", true)
                pcall(bb.call, bb, "set_DisableSelfControlFlashLightByExternal", false)
                pcall(bb.call, bb, "set_IsDisableFlashLightSwitching", false)
            end
            if fl_bits & 2 ~= 0 then pcall(bb.call, bb, "set_HasLighter", true) end
        end
    end
    local neq = ngo:call("getComponent(System.Type)", sdk.typeof("app.PlayerEquipment"))
    if neq and orig_inv then
        pcall(neq.call, neq, "setup(app.PlayerContext, app.Inventory)", pc, orig_inv)
        coroutine.yield()
        local have = {}
        for _, w in ipairs(elements(neq:call("getWeapons")) or {}) do
            local okw, wid = pcall(w.call, w, "get_WeaponID")
            if okw and wid then have[wid:call("ToString")] = true end
        end
        for _, wid in ipairs(orig_wids) do
            if not have[wid:call("ToString")] then
                pcall(neq.call, neq, "addWeapon(app.WeaponID, System.Action`1<app.Arms>)", wid, nil)
            end
        end
        for _ = 1, 5 do coroutine.yield() end
        if orig_equip_wid then
            pcall(neq.call, neq, "equipWeaponForce(app.WeaponID)", orig_equip_wid)
        end
    end
    cs.swapping = false
    cs.status = "playing as " .. spec.label
    say("character switched to %s (%s)", spec.label, target_kind)
end

function cs.request(target_kind)
    if cs.swapping or me.go == nil then return false end
    -- (modified build) off unless char_swap is set in re9coop_config.json: the swap turns on whole other
    -- chapter folders inside the running scene and never off again, and hands the game a PlayerContext unit
    -- made by hand (.ctor only, fields the game fills itself left null): both fit the c0000005 crashes
    if not cfg.char_swap then
        cs.status = "character swap is off in this build (each player keeps the chapter's character)"
        return false
    end
    if target_kind == "auto" then
        if cs.story_kind == nil or me.kind == cs.story_kind then return false end
        target_kind = cs.story_kind
    end
    if not PRESETS[target_kind] or me.kind == target_kind then return false end
    if in_cutscene and in_cutscene() then cs.status = "wait for cutscene to end" return false end
    cs.swapping = true
    cs.target = target_kind
    cs.co = coroutine.create(function() run_swap(target_kind) end)
    return true
end

local function apply_perspective(force)
    if me.go == nil or me.pc == nil or cs.swapping then return end
    if ext.settled and not ext.settled() then return end
    local pref = cfg.perspective or "auto"
    local key = tostring(me.go_addr) .. "|" .. tostring(pref)
    if not force and cs.persp_applied == key then return end
    local cm = sdk.get_managed_singleton("app.CharacterManager")
    local chk = cm and cm:call("get_SwitchPlayerViewChecker")
    local id = me.pc:call("get_ID")
    if chk == nil or id == nil then return end
    local ok = false
    if pref == "fps" or pref == "tps" then
        local mode = pref == "fps" and 1 or 0 -- app.PlayerMode: 0 = TPS, 1 = FPS
        ok = pcall(chk.call, chk, "setOverwriteMode(System.String, app.ContextID, app.PlayerMode, System.Action)", "re9coop", id, mode, nil)
    else
        ok = pcall(chk.call, chk, "clearOverwriteMode(System.String, app.ContextID)", "re9coop", id)
    end
    if ok then
        pcall(chk.call, chk, "switchProc")
        cs.persp_applied = key
        -- (mod30) switched in the middle of play: the switch fades the screen out and, outside a load,
        -- nothing faded it back (the screen stayed black). Checked 4 s later and faded in if still dark.
        cs.persp_fade_t, cs.persp_fade_n = now() + 4, 0
    end
end
ext.apply_perspective = apply_perspective
cs.apply_perspective = apply_perspective

ext.charsel_tick = function()
    if cs.co then
        if coroutine.status(cs.co) == "dead" then
            cs.co, cs.swapping = nil, false
        else
            local ok, err = coroutine.resume(cs.co)
            if not ok then
                cs.status = "swap error"
                cs.co, cs.swapping = nil, false
                say("character swap failed: %s", tostring(err))
            end
        end
        return
    end
    if cfg.char_pref ~= "auto" and me.go ~= nil and cs.auto_tried ~= me.go_addr
        and ext.settled and ext.settled() and not (in_cutscene and in_cutscene()) then
        cs.auto_tried = me.go_addr
        if me.kind ~= cfg.char_pref then cs.request(cfg.char_pref) end
    end
    if me.go ~= nil and not (in_cutscene and in_cutscene()) then
        apply_perspective(false)
    end
    if cs.persp_fade_t and now() >= cs.persp_fade_t then
        -- (mod39) checked 3 times (4, 8, 12 s): a fade-out that started late stayed black
        cs.persp_fade_n = (cs.persp_fade_n or 0) + 1
        if cs.persp_fade_n < 3 then cs.persp_fade_t = now() + 4 else cs.persp_fade_t, cs.persp_fade_n = nil, 0 end
        pcall(function()
            local f = sdk.get_managed_singleton("app.FadeManager")
            if me.go and f and f:call("isAnyFadeOut") and not (in_cutscene and in_cutscene())
                and not (ext.player_busy and ext.player_busy()) and not (ext.fade_busy and ext.fade_busy()) then
                pcall(f.call, f, "clearAllFade", 0.3, "re9coop")
                for t = 0, 8 do pcall(f.call, f, "requestFadeIn", t, 0.3, nil, nil) end
                say("the screen stayed black after changing the view: faded it in")
            end
        end)
    end
end
end)()

-------------------------------------------------------------------------------------------------
-- title co-op lobby, 3D diorama and partner HUD
-------------------------------------------------------------------------------------------------
;(function()
local IDLE_PRESETS = {
    cp_A100 = {
        appear = { kind = "cp_A100", skel = "Character/ch/ch02/ch02.refskel", parts = {
            { slot = "01", mesh = "Character/ch/ch02/0200/01/00/ch0200_01_00.mesh", mat = "Character/ch/ch02/0200/01/00/ch0200_01_00_00.mdf2" },
            { slot = "02", mesh = "Character/ch/ch02/0200/02/00/ch0200_02_00.mesh", mat = "Character/ch/ch02/0200/02/00/ch0200_02_00_00.mdf2" },
            { slot = "09", mesh = "Character/ch/ch02/0200/09/00/ch0200_09_00.mesh", mat = "Character/ch/ch02/0200/09/00/ch0200_09_00_00.mdf2" },
            { slot = "10", mesh = "Character/ch/ch02/0200/10/00/ch0200_10_00.mesh", mat = "Character/ch/ch02/0200/10/00/ch0200_10_00_00.mdf2" },
            { slot = "14", mesh = "Character/ch/ch02/0200/14/00/ch0200_14_00.mesh", mat = "Character/ch/ch02/0200/14/00/ch0200_14_00_00.mdf2" },
            { slot = "21", mesh = "Character/ch/ch02/0200/21/00/ch0200_21_00.mesh", mat = "Character/ch/ch02/0200/21/00/ch0200_21_00_00.mdf2" },
            { slot = "40", mesh = "Character/ch/ch02/0200/40/00/ch0200_40_00.mesh", mat = "Character/ch/ch02/0200/40/00/ch0200_40_00_00.mdf2" },
            { slot = "50", mesh = "Character/ch/ch02/0200/50/00/ch0200_50_00.mesh", mat = "Character/ch/ch02/0200/50/00/ch0200_50_00_00.mdf2" },
        }, names = {
            "root", "C_Prop_Root_A", "Hip", "R_Leg_Upper", "R_Leg_Lower", "R_Leg_Ankle", "R_Leg_Foot", "R_Leg_Toes",
            "R_Leg_ToesEnd", "R_Prop_Hip_A", "Spine_0", "Spine_1", "Spine_2", "R_Arm_Clavicle", "R_Arm_Upper",
            "R_Arm_Lower", "R_Arm_Hand", "R_Hand_Palm", "R_Hand_PinkyF_1", "R_Hand_PinkyF_2", "R_Hand_PinkyF_3",
            "R_Hand_RingF_1", "R_Hand_RingF_2", "R_Hand_RingF_3", "R_Wep", "R_Hand_ThumbF_1", "R_Hand_ThumbF_2",
            "R_Hand_ThumbF_3", "R_Hand_MiddleF_1", "R_Hand_MiddleF_2", "R_Hand_MiddleF_3", "R_Hand_IndexF_1",
            "R_Hand_IndexF_2", "R_Hand_IndexF_3", "L_Arm_Clavicle", "L_Arm_Upper", "L_Arm_Lower", "L_Arm_Hand",
            "L_Hand_MiddleF_1", "L_Hand_MiddleF_2", "L_Hand_MiddleF_3", "L_Wep", "L_Hand_Palm", "L_Hand_RingF_1",
            "L_Hand_RingF_2", "L_Hand_RingF_3", "L_Hand_PinkyF_1", "L_Hand_PinkyF_2", "L_Hand_PinkyF_3",
            "L_Hand_ThumbF_1", "L_Hand_ThumbF_2", "L_Hand_ThumbF_3", "L_Hand_IndexF_1", "L_Hand_IndexF_2",
            "L_Hand_IndexF_3", "Neck_0", "Neck_1", "Head_0", "C_Prop_Cam_A", "L_Leg_Upper", "L_Leg_Lower",
            "L_Leg_Ankle", "L_Leg_Foot", "L_Leg_Toes", "L_Leg_ToesEnd", "C_Prop_Spine2_A", "C_Prop_Ground_A", "GroundAngle",
        } },
        root = Vector3f.new(0.0000, 0.0000, 0.0000),
        hip = Vector3f.new(0.0000, 0.9438, 0.0000),
        j = {
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000),
            Quaternion.new(0.7045, -0.0975, -0.1132, 0.6938), Quaternion.new(-0.0096, 0.9987, -0.0345, -0.0349),
            Quaternion.new(0.9939, 0.0001, 0.1104, -0.0006), Quaternion.new(0.9949, -0.0555, -0.0767, -0.0336),
            Quaternion.new(0.7032, -0.0050, -0.7108, -0.0158), Quaternion.new(1.0000, 0.0000, -0.0004, -0.0000),
            Quaternion.new(1.0000, 0.0000, 0.0000, -0.0000), Quaternion.new(0.7071, 0.0000, 0.0000, -0.7071),
            Quaternion.new(0.9776, 0.1482, -0.1482, -0.0166), Quaternion.new(0.9792, -0.0000, 0.2030, 0.0000),
            Quaternion.new(0.9974, 0.0000, 0.0722, -0.0000), Quaternion.new(0.0550, 0.7611, -0.6275, 0.1548),
            Quaternion.new(0.8448, 0.1373, 0.0420, -0.5155), Quaternion.new(0.9544, -0.0000, -0.2985, 0.0000),
            Quaternion.new(0.9824, 0.1738, 0.0417, 0.0537), Quaternion.new(0.9982, -0.0180, -0.0426, -0.0387),
            Quaternion.new(0.8550, -0.2164, 0.1258, -0.4542), Quaternion.new(0.8109, 0.0000, 0.0000, -0.5852),
            Quaternion.new(0.9085, 0.0000, 0.0000, -0.4179), Quaternion.new(0.8104, -0.1794, 0.1296, -0.5425),
            Quaternion.new(0.8312, 0.0000, 0.0000, -0.5560), Quaternion.new(0.8987, 0.0000, 0.0000, -0.4385),
            Quaternion.new(0.5325, -0.6184, -0.2941, 0.4975), Quaternion.new(0.6302, 0.5634, -0.4965, 0.1971),
            Quaternion.new(0.9278, 0.0000, 0.0000, -0.3731), Quaternion.new(0.9744, 0.0000, 0.0000, -0.2250),
            Quaternion.new(0.8535, -0.1010, 0.0945, -0.5024), Quaternion.new(0.7687, 0.0000, 0.0000, -0.6396),
            Quaternion.new(0.8848, 0.0000, 0.0000, -0.4660), Quaternion.new(0.9788, -0.0345, -0.0320, -0.1995),
            Quaternion.new(0.9991, 0.0000, 0.0000, -0.0434), Quaternion.new(0.9999, 0.0000, 0.0000, -0.0150),
            Quaternion.new(0.6352, 0.2137, 0.1261, -0.7314), Quaternion.new(0.8302, 0.1702, -0.1006, -0.5212),
            Quaternion.new(-0.9674, 0.0000, 0.2532, 0.0000), Quaternion.new(0.9686, 0.2352, -0.0016, 0.0805),
            Quaternion.new(0.9963, -0.0003, -0.0350, -0.0788), Quaternion.new(0.9559, 0.0000, 0.0000, -0.2937),
            Quaternion.new(0.9878, 0.0000, 0.0000, -0.1557), Quaternion.new(0.9979, 0.0645, 0.0000, 0.0000),
            Quaternion.new(0.9928, -0.1049, -0.0391, -0.0423), Quaternion.new(0.9859, -0.0415, 0.0539, -0.1530),
            Quaternion.new(0.9541, 0.0000, 0.0000, -0.2994), Quaternion.new(0.9736, 0.0000, 0.0000, -0.2281),
            Quaternion.new(0.9766, -0.0615, 0.0859, -0.1874), Quaternion.new(0.9416, 0.0000, 0.0000, -0.3368),
            Quaternion.new(0.9879, 0.0000, 0.0000, -0.1553), Quaternion.new(0.6478, 0.6107, -0.4271, 0.1579),
            Quaternion.new(0.9512, 0.0000, 0.0000, -0.3084), Quaternion.new(0.9848, 0.0000, 0.0000, -0.1740),
            Quaternion.new(0.9977, 0.0493, -0.0451, 0.0124), Quaternion.new(0.9738, 0.0000, 0.0000, -0.2275),
            Quaternion.new(0.9939, 0.0000, 0.0000, -0.1101), Quaternion.new(0.9772, -0.0000, -0.2123, 0.0000),
            Quaternion.new(1.0000, -0.0000, -0.0058, -0.0000), Quaternion.new(0.9945, 0.0000, 0.1045, 0.0000),
            Quaternion.new(0.7071, 0.0000, 0.0000, -0.7071), Quaternion.new(-0.0792, 0.0879, -0.0839, 0.9894),
            Quaternion.new(0.9949, 0.0002, 0.1010, -0.0019), Quaternion.new(0.9947, -0.0399, -0.0110, -0.0945),
            Quaternion.new(0.7029, 0.0119, -0.7104, 0.0328), Quaternion.new(1.0000, -0.0000, -0.0004, 0.0000),
            Quaternion.new(1.0000, 0.0000, -0.0000, 0.0000), Quaternion.new(-0.0000, 0.0000, 1.0000, 0.0000),
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000),
        },
    },
    cp_A000 = {
        appear = { kind = "cp_A000", skel = "Character/ch/ch01/ch01.refskel", parts = {
            { slot = "01", mesh = "Character/ch/ch01/0100/01/01/ch0100_01_01.mesh", mat = "Character/ch/ch01/0100/01/01/ch0100_01_01_00.mdf2" },
            { slot = "02", mesh = "Character/ch/ch01/0100/02/01/ch0100_02_01.mesh", mat = "Character/ch/ch01/0100/02/01/ch0100_02_01_00.mdf2" },
            { slot = "09", mesh = "Character/ch/ch01/0100/09/00/ch0100_09_00.mesh", mat = "Character/ch/ch01/0100/09/00/ch0100_09_00_00.mdf2" },
            { slot = "10", mesh = "Character/ch/ch01/0100/10/00/ch0100_10_00.mesh", mat = "Character/ch/ch01/0100/10/00/ch0100_10_00_00.mdf2" },
            { slot = "21", mesh = "Character/ch/ch01/0100/21/00/ch0100_21_00.mesh", mat = "Character/ch/ch01/0100/21/00/ch0100_21_00_00.mdf2" },
            { slot = "40", mesh = "Character/ch/ch01/0100/40/01/ch0100_40_01.mesh", mat = "Character/ch/ch01/0100/40/01/ch0100_40_01_00.mdf2" },
            { slot = "43", mesh = "Character/ch/ch01/0100/43/01/ch0100_43_01.mesh", mat = "Character/ch/ch01/0100/43/01/ch0100_43_01_00.mdf2" },
            { slot = "45", mesh = "Character/ch/ch01/0100/45/00/ch0100_45_00.mesh", mat = "Character/ch/ch01/0100/45/00/ch0100_45_00_00.mdf2" },
            { slot = "50", mesh = "Character/ch/ch01/0100/50/01/ch0100_50_01.mesh", mat = "Character/ch/ch01/0100/50/01/ch0100_50_01_00.mdf2" },
        }, names = {
            "root", "Hip", "R_Leg_Upper", "R_Leg_Lower", "R_Leg_Ankle", "R_Leg_Foot", "R_Leg_Toes", "R_Leg_ToesEnd",
            "R_Prop_Hip_A", "R_HipWepChainA_0_0", "R_HipWepChainA_0_1", "C_Prop_Hip_B", "C_HipWepChainA_0_0",
            "C_HipWepChainA_0_1", "C_Prop_Hip_A", "Spine_0", "Spine_1", "Spine_2", "R_Arm_Clavicle", "R_Arm_Upper",
            "R_Arm_Lower", "R_Arm_Hand", "R_Hand_Palm", "R_Hand_PinkyF_1", "R_Hand_PinkyF_2", "R_Hand_PinkyF_3",
            "R_Hand_RingF_1", "R_Hand_RingF_2", "R_Hand_RingF_3", "R_Wep", "R_Hand_ThumbF_1", "R_Hand_ThumbF_2",
            "R_Hand_ThumbF_3", "R_Hand_MiddleF_1", "R_Hand_MiddleF_2", "R_Hand_MiddleF_3", "R_Hand_IndexF_1",
            "R_Hand_IndexF_2", "R_Hand_IndexF_3", "L_Arm_Clavicle", "L_Arm_Upper", "L_Arm_Lower", "L_Arm_Hand",
            "L_Hand_MiddleF_1", "L_Hand_MiddleF_2", "L_Hand_MiddleF_3", "L_Wep", "L_Hand_Palm", "L_Hand_RingF_1",
            "L_Hand_RingF_2", "L_Hand_RingF_3", "L_Hand_PinkyF_1", "L_Hand_PinkyF_2", "L_Hand_PinkyF_3",
            "L_Hand_ThumbF_1", "L_Hand_ThumbF_2", "L_Hand_ThumbF_3", "L_Hand_IndexF_1", "L_Hand_IndexF_2",
            "L_Hand_IndexF_3", "Neck_0", "Neck_1", "Head_0", "C_Prop_Cam_A", "C_Prop_Spine2_A", "L_BackWepSec_0Offset",
            "L_BackWepSec_0", "L_BackWepSec_1Offset", "L_BackWepSec_1", "L_BackWepSideChain_0", "L_BackWepChain_0",
            "L_BackWepTwistChain_0", "L_Prop_BackWepOffset_A", "L_BackWepTwistChain_1", "L_BackWepChain_1",
            "L_BackWepSideChain_1", "L_Leg_Upper", "L_Leg_Lower", "L_Leg_Ankle", "L_Leg_Foot", "L_Leg_Toes",
            "L_Leg_ToesEnd", "C_Prop_Ground_A", "GroundAngle",
        } },
        root = Vector3f.new(0.0000, 0.0000, 0.0000),
        hip = Vector3f.new(-0.0004, 0.9135, -0.0044),
        j = {
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(0.6988, -0.2652, -0.1243, 0.6525),
            Quaternion.new(0.1216, 0.9743, -0.1795, 0.0598), Quaternion.new(0.9820, -0.0016, 0.1885, -0.0038),
            Quaternion.new(0.9813, -0.0980, -0.0912, -0.1381), Quaternion.new(0.7065, -0.0072, -0.7066, -0.0383),
            Quaternion.new(0.9999, 0.0000, -0.0060, 0.0000), Quaternion.new(1.0000, 0.0000, -0.0001, 0.0000),
            Quaternion.new(0.6943, -0.0106, -0.0034, -0.7196), Quaternion.new(0.7945, 0.0685, -0.5997, -0.0666),
            Quaternion.new(1.0000, -0.0001, 0.0000, 0.0000), Quaternion.new(-0.6963, 0.0158, -0.0024, 0.7176),
            Quaternion.new(0.9947, 0.0000, 0.1024, -0.0004), Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000),
            Quaternion.new(0.7071, 0.0000, 0.0000, -0.7072), Quaternion.new(0.9995, -0.0173, -0.0134, -0.0203),
            Quaternion.new(0.9977, -0.0305, -0.0587, -0.0084), Quaternion.new(0.9907, -0.0140, -0.1330, 0.0232),
            Quaternion.new(0.0045, 0.6844, -0.7239, -0.0866), Quaternion.new(0.7738, -0.2248, -0.3317, -0.4905),
            Quaternion.new(0.5279, 0.0000, -0.8493, 0.0000), Quaternion.new(0.8838, -0.0558, -0.0783, 0.4578),
            Quaternion.new(0.9780, -0.1749, -0.0438, -0.1048), Quaternion.new(0.8120, -0.0033, 0.1967, -0.5495),
            Quaternion.new(0.7626, 0.0000, 0.0000, -0.6469), Quaternion.new(0.8967, 0.0000, 0.0000, -0.4425),
            Quaternion.new(0.8231, 0.0592, 0.2370, -0.5127), Quaternion.new(0.7761, 0.0000, 0.0000, -0.6306),
            Quaternion.new(0.8337, 0.0000, 0.0000, -0.5522), Quaternion.new(0.6235, -0.6076, -0.3254, 0.3692),
            Quaternion.new(0.4791, 0.7096, -0.5113, 0.0732), Quaternion.new(0.9442, 0.0000, 0.0000, -0.3293),
            Quaternion.new(0.9977, 0.0000, 0.0000, -0.0676), Quaternion.new(0.7761, -0.0209, 0.0909, -0.6237),
            Quaternion.new(0.7417, 0.0000, 0.0000, -0.6708), Quaternion.new(0.8784, 0.0000, 0.0000, -0.4779),
            Quaternion.new(0.9472, 0.0638, -0.0837, -0.3028), Quaternion.new(0.9999, 0.0000, 0.0000, 0.0076),
            Quaternion.new(0.9997, 0.0000, 0.0000, 0.0211), Quaternion.new(0.7159, -0.0650, -0.0760, -0.6911),
            Quaternion.new(0.5916, -0.1806, -0.6734, -0.4050), Quaternion.new(0.7806, 0.0000, -0.6250, 0.0000),
            Quaternion.new(0.8634, 0.2176, -0.1573, 0.4269), Quaternion.new(0.9168, -0.0302, 0.0348, -0.3966),
            Quaternion.new(0.8473, 0.0000, 0.0000, -0.5311), Quaternion.new(0.9796, 0.0000, 0.0000, -0.2010),
            Quaternion.new(0.9983, 0.0554, 0.0153, 0.0042), Quaternion.new(0.9777, -0.1696, -0.0694, -0.1026),
            Quaternion.new(0.9307, 0.0454, 0.2415, -0.2709), Quaternion.new(0.8183, 0.0000, 0.0000, -0.5748),
            Quaternion.new(0.9805, 0.0000, 0.0000, -0.1962), Quaternion.new(0.9280, 0.0089, 0.2630, -0.2637),
            Quaternion.new(0.8459, 0.0000, 0.0000, -0.5333), Quaternion.new(0.9552, 0.0000, 0.0000, -0.2959),
            Quaternion.new(0.7292, 0.5610, -0.3315, 0.2087), Quaternion.new(0.9365, 0.0000, 0.0000, -0.3507),
            Quaternion.new(0.9957, 0.0000, 0.0000, -0.0924), Quaternion.new(0.9389, 0.0215, 0.0207, -0.3429),
            Quaternion.new(0.9026, 0.0000, 0.0000, -0.4304), Quaternion.new(0.9618, 0.0000, 0.0000, -0.2737),
            Quaternion.new(0.9558, 0.0302, -0.2905, -0.0318), Quaternion.new(0.9964, 0.0543, 0.0624, 0.0181),
            Quaternion.new(0.9685, 0.1571, 0.1616, -0.1057), Quaternion.new(0.7071, 0.0000, 0.0000, -0.7072),
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(0.7070, 0.0100, -0.0101, -0.7071),
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000),
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(0.9998, -0.0193, -0.0024, -0.0001),
            Quaternion.new(0.9706, -0.0001, -0.0001, -0.2404), Quaternion.new(0.9984, -0.0001, -0.0560, 0.0000),
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000),
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000),
            Quaternion.new(0.1648, -0.0572, -0.0098, -0.9847), Quaternion.new(0.9864, 0.0012, 0.1640, 0.0040),
            Quaternion.new(0.9622, -0.2454, 0.0138, -0.1171), Quaternion.new(-0.7365, 0.0144, 0.6757, 0.0299),
            Quaternion.new(0.9999, 0.0000, -0.0052, 0.0000), Quaternion.new(1.0000, -0.0001, 0.0000, 0.0000),
            Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000), Quaternion.new(1.0000, 0.0000, 0.0000, 0.0000),
        },
    },
}

local CHAR_CODE = { auto = 0, cp_A000 = 1, cp_A100 = 2 }
local CODE_CHAR = { [0] = "auto", [1] = "cp_A000", [2] = "cp_A100" }
local PERSP_CODE = { auto = 0, fps = 1, tps = 2 }
local CODE_PERSP = { [0] = "auto", [1] = "fps", [2] = "tps" }

local COOP_SELECT_TYPE = 8 -- ExtraGame spare slot from _SelectItemDataTable

local lobby = {
    open = false,
    ui1010 = nil,
    cam = nil,
    saved_cam = nil,
    slots = {},
    scene_idx = 1,
    friends = nil,
    friends_t = 0,
    last_send = 0,
    last_key = "",
    card_pos = {},
    rows = {},
    rows_sig = "",
    orig_list = nil,
    orig_count = 0,
    last_nav_t = 0,
    note = "",
    note_until = 0,
    lights = {},
}
ext.lobby = lobby

local function disp_size()
    local ok, s = pcall(imgui.get_display_size)
    if ok and s and s.x > 0 then return s.x, s.y end
    return 1920, 1080
end

local function char_title(kind)
    if kind == "cp_A000" then return "LEON" end
    if kind == "cp_A100" then return "GRACE" end
    return "STORY"
end

local function char_short(kind)
    if kind == "cp_A000" then return "Leon" end
    if kind == "cp_A100" then return "Grace" end
    return "Story"
end

local function persp_short(p)
    if p == "fps" then return "First Person" end
    if p == "tps" then return "Third Person" end
    return "Story default"
end

local function lobby_msg()
    local cc = CHAR_CODE[cfg.char_pref] or 0
    local pc = PERSP_CODE[cfg.perspective] or 0
    local r = (lobby.open or me.go ~= nil) and 1 or 0
    return string.pack("<BBBB", MSG.LOBBY, cc, pc, r)
end

local function send_lobby_state(to)
    if net == nil or ext.send_ctrl == nil then return end
    local st = ext.session and ext.session.status or (net and net.status())
    if st == nil or st.state ~= "in_lobby" then return end
    ext.send_ctrl(lobby_msg(), to)
    lobby.last_send = ext.now()
    lobby.last_key = tostring(cfg.char_pref) .. "|" .. tostring(cfg.perspective) .. "|" .. tostring(lobby.open)
end

ext.lobby_announce = function(to)
    send_lobby_state(to)
end

ext.lobby_ctrl = function(from, _, data)
    if #data < 4 then return end
    local _, cc, pc, r = string.unpack("<BBBB", data)
    local p = ext.peers and ext.peers[from]
    if p == nil then return end
    p.lobby = {
        char = CODE_CHAR[cc] or "auto",
        persp = CODE_PERSP[pc] or "auto",
        ready = r == 1,
        t = ext.now(),
    }
end

local function remote_lobby_partners()
    local st = ext.session and ext.session.status or (net and net.status())
    if st == nil or st.state ~= "in_lobby" then return {} end
    local out = {}
    for _, m in ipairs(st.members or {}) do
        if m.id ~= st.me then
            out[#out + 1] = { m = m, peer = ext.peers and ext.peers[m.id] or nil }
        end
    end
    table.sort(out, function(a, b)
        local ha = (st.owner and a.m.id == st.owner) and 0 or 1
        local hb = (st.owner and b.m.id == st.owner) and 0 or 1
        if ha ~= hb then return ha < hb end
        return tostring(a.m.id) < tostring(b.m.id)
    end)
    return out
end

local function cur_scene()
    local sm = sdk.get_native_singleton("via.SceneManager")
    local td = sdk.find_type_definition("via.SceneManager")
    return sm and td and sdk.call_native_func(sm, td, "get_CurrentScene") or nil
end

local function find_diorama()
    local scene = cur_scene()
    local dt = sdk.typeof("app.TitleDioramaControllerV2")
    local list = scene and dt and scene:call("findComponents(System.Type)", dt)
    local all = list and elements(list) or {}
    return all[1]
end

local function find_ui1010()
    if lobby.ui1010 then
        local ok, v = pcall(lobby.ui1010.call, lobby.ui1010, "get_Valid")
        if ok and v then return lobby.ui1010 end
        lobby.ui1010 = nil
    end
    local scene = cur_scene()
    local dt = sdk.typeof("app.UI1010GuiBehavior")
    local list = scene and dt and scene:call("findComponents(System.Type)", dt)
    local ui = list and elements(list)[1] or nil
    if ui then lobby.ui1010 = ui end
    return ui
end

local function find_ui0400()
    local scene = cur_scene()
    local dt = sdk.typeof("app.UI0400GuiBehavior")
    local list = scene and dt and scene:call("findComponents(System.Type)", dt)
    return list and elements(list)[1] or nil
end

local empty_guid = nil
local function get_empty_guid()
    if empty_guid == nil then
        local gt = sdk.find_type_definition("System.Guid")
        if gt then empty_guid = ValueType.new(gt) end
    end
    return empty_guid
end

-- (modified build) the title menu's texts are written only while that menu is up and steady, and only
-- when they change. They were written every frame; once Continue / Load / New Game started, the menu's
-- GUI was being torn down and a write into a text already gone crashed the game (c0000005 after
-- "Exception thrown in REMethodDefinition::invoke for via.gui.Text.set_Message" and
-- GuiFluentScrollListHelper.setSelectItemIndex, 2026-12-19 logs).
lobby.gui_block_until = 0
lobby.gui_text = {} -- element address -> last text written
lobby.block_gui = function(secs)
    lobby.gui_block_until = math.max(lobby.gui_block_until or 0, ext.now() + (secs or 60))
    lobby.gui_text = {}
    lobby.ui1010 = nil
end
lobby.gui_ok = function()
    if me.go ~= nil then return false end
    if ext.now() < (lobby.gui_block_until or 0) then return false end
    return ext.title_controller ~= nil and ext.title_controller() ~= nil -- menu ready (phase 7)
end
local function gui_set_text(el, txt)
    txt = txt or ""
    local a = el:get_address()
    if lobby.gui_text[a] == txt then return end
    lobby.gui_text[a] = txt
    local eg = get_empty_guid()
    if eg then pcall(el.call, el, "set_MessageId", eg) end
    pcall(el.call, el, "set_Message", txt)
end

local function set_guide_desc(txt)
    if not lobby.gui_ok() then return end
    local u4 = find_ui0400()
    if u4 == nil then return end
    pcall(function()
        local dt = u4:get_field("_DescriptionText")
        if dt then gui_set_text(dt, txt) end
    end)
end

local function set_item_text(row_ctrl, txt, dim, hide_new)
    if row_ctrl == nil or not lobby.gui_ok() then return end
    local c = row_ctrl:call("get_Child")
    while c do
        local nm = c:call("get_Name")
        if nm == "m_name" then
            gui_set_text(c, txt)
            if dim ~= nil then
                pcall(c.call, c, "set_Alpha", dim and 0.45 or 1.0)
            end
        elseif hide_new and nm == "newicon" then
            pcall(c.call, c, "set_Visible", false)
        end
        c = c:call("get_Next")
    end
end

local function destroy_slot(slot)
    if slot and slot.pup then
        pcall(slot.pup.destroy, slot.pup)
    end
    return nil
end

local function destroy_stage_lights()
    for i, go in ipairs(lobby.lights or {}) do
        pcall(go.call, go, "destroy", go)
        lobby.lights[i] = nil
    end
end

local function make_stage_light(name, pos, intensity, range)
    local go_td = sdk.find_type_definition("via.GameObject")
    local t_pl = sdk.typeof("via.render.PointLight")
    if not (go_td and t_pl) then return nil end
    local go = sdk.call_native_func(nil, go_td, "create(System.String)", name)
    if go == nil then return nil end
    local pl = go:call("createComponent(System.Type)", t_pl)
    if pl == nil then
        pcall(go.call, go, "destroy", go)
        return nil
    end
    local tr = go:call("get_Transform")
    if tr then pcall(tr.call, tr, "set_Position", pos) end
    pcall(pl.call, pl, "set_Enabled", true)
    pcall(pl.call, pl, "set_Intensity", intensity)
    pcall(pl.call, pl, "set_Radius", 0.25)
    pcall(pl.call, pl, "set_ReferenceEffectiveRange", range)
    pcall(pl.call, pl, "set_InfluenceRadiusTail", range)
    pcall(pl.call, pl, "set_ShadowEnable", false)
    return go
end

local function ensure_stage_lights()
    if #lobby.lights > 0 then
        local ok, valid = pcall(lobby.lights[1].call, lobby.lights[1], "get_Valid")
        if ok and valid then return end
        destroy_stage_lights()
    end
    local k = make_stage_light("re9coop_lobby_key", Vector3f.new(8.60, 2.20, -0.25), 2800.0, 11.0)
    local f = make_stage_light("re9coop_lobby_fill", Vector3f.new(5.20, 2.30, -0.45), 1400.0, 9.0)
    if k then lobby.lights[#lobby.lights + 1] = k end
    if f then lobby.lights[#lobby.lights + 1] = f end
end

local function clear_diorama()
    for i = 1, (ext.MAX_PLAYERS or 4) do
        lobby.slots[i] = destroy_slot(lobby.slots[i])
    end
    lobby.card_pos = {}
    destroy_stage_lights()
    if lobby.cam and lobby.saved_cam then
        pcall(function()
            local tr = lobby.cam:call("get_GameObject"):call("get_Transform")
            tr:call("set_Position", lobby.saved_cam.pos)
            tr:call("set_Rotation", lobby.saved_cam.rot)
            if lobby.saved_cam.vert ~= nil then
                pcall(lobby.cam.call, lobby.cam, "set_VerticalEnable", lobby.saved_cam.vert)
            end
            lobby.cam:call("set_FOV", lobby.saved_cam.fov)
        end)
    end
    lobby.cam, lobby.saved_cam, lobby.dof, lobby.mb = nil, nil, nil, nil
end

local function apply_diorama_scene(idx)
    local dc = find_diorama()
    if dc == nil then return end
    pcall(function()
        local sp = idx == 2
        local def = dc:get_field("_DefaultTitleResourceFolderObjs")
        local spec = dc:get_field("_SpecialTitleResourceFolderObjs")
        local sw0 = dc:get_field("_SwitchEnableObjs_Camera0")
        local sw1 = dc:get_field("_SwitchEnableObjs_Camera1")
        if def then pcall(dc.call, dc, "setEnableGameObjectRefs(via.GameObjectRef[], System.Boolean)", def, not sp) end
        if spec then pcall(dc.call, dc, "setEnableGameObjectRefs(via.GameObjectRef[], System.Boolean)", spec, sp) end
        if sw0 then pcall(dc.call, dc, "setEnableGameObjectRefs(via.GameObjectRef[], System.Boolean)", sw0, not sp) end
        if sw1 then pcall(dc.call, dc, "setEnableGameObjectRefs(via.GameObjectRef[], System.Boolean)", sw1, sp) end
    end)
end

local function cycle_char(dir)
    local order = { "auto", "cp_A100", "cp_A000" }
    local idx = 1
    for i, v in ipairs(order) do
        if cfg.char_pref == v then idx = i break end
    end
    idx = ((idx - 1 + dir) % #order) + 1
    cfg.char_pref = order[idx]
    ext.save_cfg()
    send_lobby_state()
end

local function cycle_persp(dir)
    local order = { "auto", "tps", "fps" }
    local idx = 1
    for i, v in ipairs(order) do
        if cfg.perspective == v then idx = i break end
    end
    idx = ((idx - 1 + dir) % #order) + 1
    cfg.perspective = order[idx]
    ext.save_cfg()
    send_lobby_state()
end

local function set_note(txt)
    lobby.note = txt
    lobby.note_until = ext.now() + 4.0
end

local function build_lobby_rows()
    local rows = {}
    local st = ext.session and ext.session.status or (net and net.status())
    local in_l = st and st.state == "in_lobby"
    local is_host = in_l and st.is_host
    local t_now = ext.now()
    if t_now < (lobby.note_until or 0) and lobby.note ~= "" then
        -- surface note in description bar as well
    end

    if net == nil then
        rows[#rows + 1] = {
            id = "err",
            label = "re9coop_net.dll missing",
            desc = "Place re9coop_net.dll into reframework/plugins.",
            dim = true,
            action = function() end,
        }
    elseif not in_l then
        if st and (st.state == "creating" or st.state == "joining") then
            rows[#rows + 1] = {
                id = "conn",
                label = st.direct and ("Connecting to " .. tostring(st.direct_addr) .. "...") or "Connecting to Steam Lobby...",
                desc = st.direct and "Waiting for the host to answer (same LAN / VPN network, host's session started)."
                    or "Please wait while Steam creates or joins the lobby.",
                dim = true,
                action = function() end,
            }
        else
            if st and st.state == "error" and (st.error or "") ~= "" then
                rows[#rows + 1] = {
                    id = "net_err",
                    label = "Connection failed",
                    desc = tostring(st.error),
                    dim = true,
                    action = function() end,
                }
            end
            if lobby.friends == nil or t_now - lobby.friends_t > 4 then
                lobby.friends = net.friends()
                lobby.friends_t = t_now
            end
            -- (mod56) first in the list: Co-op, confirm, and in
            local any_friend, playing = false, {}
            for _, f in ipairs(lobby.friends or {}) do
                if f.lobby ~= "" then
                    any_friend = true
                    rows[#rows + 1] = {
                        id = "jf_" .. tostring(f.id),
                        label = "Join Friend: " .. f.name,
                        desc = "Join " .. f.name .. "'s open co-op session.",
                        action = function() ext.join_friend(f) end,
                    }
                else
                    playing[#playing + 1] = f.name
                end
            end
            local steam_ok = st and st.steam
            rows[#rows + 1] = {
                id = "host",
                label = "Start a Session",
                desc = steam_ok and "Host a new Steam co-op lobby for up to 4 players."
                    or "Steam isn't available: hosts a direct session (LAN / Radmin VPN) instead.",
                action = function()
                    if ext.session then ext.session.left, ext.session.rj = false, nil end
                    if steam_ok then
                        net.host(ext.MAX_PLAYERS or 4, cfg.public_lobby and 2 or 1)
                    else
                        local _, msg = ext.host_direct()
                        set_note(msg)
                    end
                end,
            }
            if net.direct_host then
                local addrs = ext.direct_addrs()
                rows[#rows + 1] = {
                    id = "host_direct",
                    label = "Start a Direct Session (LAN / Radmin VPN)",
                    desc = "Host without Steam: friends join " .. (addrs[1] or "your IP") .. " (UDP port " .. cfg.direct_port
                        .. ") with Join by Clipboard. Same LAN or VPN network, or forward the port.",
                    action = function()
                        local _, msg = ext.host_direct()
                        set_note(msg)
                    end,
                }
            end
            if not any_friend then
                rows[#rows + 1] = {
                    id = "friends_refresh",
                    label = "Friends (Refresh)",
                    desc = #playing > 0 and (table.concat(playing, ", ") .. " in the game, with no session open yet. This list looks again by itself.")
                        or "No Steam friends hosting right now. This list looks again by itself.",
                    action = function()
                        lobby.friends = net.friends()
                        lobby.friends_t = ext.now()
                        set_note("Refreshed Steam friends list (" .. tostring(#(lobby.friends or {})) .. " playing RE9)")
                    end,
                }
            end
            rows[#rows + 1] = {
                id = "join_clip",
                label = "Join by Clipboard (Lobby ID or IP)",
                desc = "Copy a friend's Lobby ID, or a direct host's IP (26.1.2.3 or 26.1.2.3:27450), then click here.",
                action = function()
                    local clip_fn = (imgui and imgui.get_clipboard) or sdk.get_clipboard
                    local ok, clip = pcall(clip_fn)
                    clip = ok and type(clip) == "string" and clip:match("^%s*(.-)%s*$") or ""
                    if ext.join_any(clip) then
                        set_note("Joining " .. clip .. "...")
                    else
                        set_note("Clipboard has no Lobby ID or IP address (copy it first, or join a Steam friend)")
                    end
                end,
            }
        end
    elseif is_host then
        local has_save = ext.has_own_save and ext.has_own_save()
        if has_save then
            rows[#rows + 1] = {
                id = "continue",
                label = "Continue Last Save",
                desc = "Load your latest save right into co-op with your lobby.",
                action = function() lobby.launch_continue() end,
            }
        end
        rows[#rows + 1] = {
            id = "load",
            label = "Load Save...",
            desc = "Choose any saved slot to start your co-op session.",
            action = function() lobby.launch_load() end,
        }
        rows[#rows + 1] = {
            id = "newgame",
            label = "New Game",
            desc = "Start a brand new campaign co-op run from the beginning.",
            action = function() lobby.launch_new() end,
        }
        if st.direct then
            local addrs = ext.direct_addrs()
            local port = tostring(st.direct_addr):match(":(%d+)$") or tostring(cfg.direct_port)
            for i, a in ipairs(addrs) do
                if i > 3 then break end
                local full = a .. ":" .. port
                rows[#rows + 1] = {
                    id = "copy_ip" .. i,
                    label = "Copy Your Address (" .. full .. ")",
                    desc = "Friends copy " .. full .. " and use Join by Clipboard. Radmin VPN addresses start with 26.",
                    action = function()
                        sdk.copy_to_clipboard(full)
                        set_note("Copied " .. full)
                    end,
                }
            end
        else
            rows[#rows + 1] = {
                id = "invite",
                label = "Invite Steam Friends",
                desc = "Open Steam Overlay to invite a friend directly into this session.",
                action = function()
                    net.invite()
                    set_note("Opened Steam friend invite overlay")
                end,
            }
            rows[#rows + 1] = {
                id = "copy_id",
                label = "Copy Lobby ID (" .. tostring(st.lobby) .. ")",
                desc = "Copy Lobby ID " .. tostring(st.lobby) .. " to clipboard so a friend can join.",
                action = function()
                    sdk.copy_to_clipboard(tostring(st.lobby))
                    ext.say("lobby ID %s copied", tostring(st.lobby))
                    set_note("Copied Lobby ID " .. tostring(st.lobby))
                end,
            }
        end
    else
        local ph = ext.fresh and ext.fresh.phase or nil
        local status_label = ph == "await_world" and (ext.fresh and ext.fresh.parts
                and string.format("Syncing World (%d%%)...", ext.fresh.parts.got * 100 // math.max(1, ext.fresh.parts.total))
                or "Syncing World...")
            or ph == "loading_world" and "Loading Host World..."
            or ph == "starting" and "Starting Co-op..."
            or "Ready (Waiting for Host)"
        rows[#rows + 1] = {
            id = "guest_status",
            label = status_label,
            desc = "Waiting for the host to launch Continue, Load Game, or New Game.",
            dim = false,
            action = function() end,
        }
        local cid = st.direct and tostring(st.direct_addr) or tostring(st.lobby)
        rows[#rows + 1] = {
            id = "copy_id",
            label = (st.direct and "Copy Host Address (" or "Copy Lobby ID (") .. cid .. ")",
            desc = "Copy " .. cid .. " to clipboard.",
            action = function()
                sdk.copy_to_clipboard(cid)
                set_note("Copied " .. cid)
            end,
        }
    end

    rows[#rows + 1] = {
        id = "char",
        label = "Character: " .. (cfg.char_pref == "auto" and "Story Default" or char_short(cfg.char_pref)),
        desc = "Press Left/Right or Confirm to pick Story Default, Grace, or Leon.",
        action = function() cycle_char(1) end,
        step = function(d) cycle_char(d) end,
    }
    rows[#rows + 1] = {
        id = "persp",
        label = "Control Mode: " .. persp_short(cfg.perspective),
        desc = "Press Left/Right or Confirm to set Story, Third Person, or First Person.",
        action = function() cycle_persp(1) end,
        step = function(d) cycle_persp(d) end,
    }
    if not in_l or is_host then
        rows[#rows + 1] = {
            id = "pub",
            label = "Lobby Privacy: " .. (cfg.public_lobby and "Public ID" or "Friends Only"),
            desc = "Toggle whether anyone with the Lobby ID can join or only Steam friends.",
            action = function()
                cfg.public_lobby = not cfg.public_lobby
                ext.save_cfg()
            end,
            step = function(_)
                cfg.public_lobby = not cfg.public_lobby
                ext.save_cfg()
            end,
        }
    end
    rows[#rows + 1] = {
        id = "scene",
        label = "Scene: " .. (lobby.scene_idx == 2 and "Alternate View" or "Default Studio"),
        desc = "Switch the 3D title lobby camera angle & background preset.",
        action = function()
            lobby.scene_idx = lobby.scene_idx == 1 and 2 or 1
            apply_diorama_scene(lobby.scene_idx)
        end,
        step = function(_)
            lobby.scene_idx = lobby.scene_idx == 1 and 2 or 1
            apply_diorama_scene(lobby.scene_idx)
        end,
    }
    if in_l then
        rows[#rows + 1] = {
            id = "leave",
            label = "Leave Lobby",
            desc = "Disconnect from the current co-op session and return to Title Menu.",
            action = function()
                if ext.leave_session then ext.leave_session() end
                lobby.exit(false)
            end,
        }
    end
    rows[#rows + 1] = {
        id = "back",
        label = "Back",
        desc = "Return to the main title menu (keeps any active lobby open in the background).",
        action = function() lobby.exit(false) end,
    }
    return rows
end

local function unlock_ui1010_input(ui)
    if not lobby.gui_ok() then return end
    local h = ui and ui:get_field("_ScrollListHelper")
    if h == nil then return end
    pcall(h.call, h, "setInputEnable(System.Boolean, System.Boolean)", true, true)
    local sl = h:get_field("_ScrollList")
    if sl then pcall(sl.call, sl, "set_Interactive", true) end
end

local function call_update_items(ui, vals, focus_idx)
    if ui == nil or #vals == 0 or not lobby.gui_ok() then return false end
    local t_st = sdk.typeof("app.GuiTitleSelectType")
    if t_st == nil then return false end
    local arr = sdk.create_managed_array(t_st, #vals):add_ref()
    for i, v in ipairs(vals) do
        arr[i - 1] = v
    end
    lobby.active_arr = arr
    lobby.gui_text = {}
    lobby.internal_upd = true
    local ok = pcall(ui.call, ui, "updateItems(app.GuiTitleSelectType[], app.GuiTitleSelectType, System.Boolean)", arr, 0, false)
    lobby.internal_upd = false
    if ok and focus_idx ~= nil then
        local h = ui:get_field("_ScrollListHelper")
        if h then
            local cl = math.max(0, math.min(#vals - 1, focus_idx))
            pcall(h.call, h, "setSelectItemIndex(System.Int32)", cl)
        end
    end
    unlock_ui1010_input(ui)
    return ok
end

local function ui1010_ready(ui)
    if ui == nil or me.go ~= nil or not lobby.gui_ok() then return false end
    if not (ext.title_controller and ext.title_controller() ~= nil) then return false end
    local ok_act, is_act = pcall(ui.call, ui, "get_IsActive")
    if not (ok_act and is_act) then return false end
    return true
end

local function apply_ui1010_labels(ui)
    if ui == nil or not lobby.gui_ok() then return end
    local h = ui:get_field("_ScrollListHelper")
    local sl = h and h:get_field("_ScrollList")
    if sl == nil then return end
    local s_arr = elements(sl:call("get_ItemInstTbl")) or {}
    if lobby.open then
        local rows = lobby.rows or {}
        for _, si in ipairs(s_arr) do
            local ok_i, idx = pcall(si.call, si, "get_ListIndex")
            local r = ok_i and idx ~= nil and rows[idx + 1] or nil
            if r then
                set_item_text(si, r.label, r.dim, true)
            end
        end
    elseif cfg.title_coop_menu and lobby.coop_idx ~= nil then
        for _, si in ipairs(s_arr) do
            local ok_i, idx = pcall(si.call, si, "get_ListIndex")
            if ok_i and idx == lobby.coop_idx then
                set_item_text(si, "Co-op", false, true)
            end
        end
    end
end

local function sync_ui1010_list(ui)
    if not ui1010_ready(ui) then return end
    local h = ui:get_field("_ScrollListHelper")
    local sl = h and h:get_field("_ScrollList")
    if h == nil or sl == nil then return end

    if lobby.open then
        local rows = build_lobby_rows()
        -- (mod56) a friend's row coming or going mustn't put another one under the cursor
        local keep
        pcall(function()
            local at = h:call("get_SelectItemIndex")
            local was = lobby.rows and lobby.rows[at + 1]
            if was == nil or (rows[at + 1] and rows[at + 1].id == was.id) then return end
            for i, x in ipairs(rows) do if x.id == was.id then keep = i - 1 end end
        end)
        lobby.rows = rows
        local parts = {}
        for i, r in ipairs(rows) do parts[i] = r.id .. "=" .. r.label end
        local sig = table.concat(parts, "|")
        local cur_cnt = sl:call("get_ItemCount")
        if cur_cnt ~= #rows and #rows > 0 then
            local prev_idx = 0
            pcall(function() prev_idx = h:call("get_SelectItemIndex") end)
            local vals = {}
            for i = 1, #rows do vals[i] = 0 end
            call_update_items(ui, vals, keep or prev_idx or 0)
        elseif keep then
            pcall(h.call, h, "setSelectItemIndex(System.Int32)", keep)
        end
        lobby.rows_sig = sig
        apply_ui1010_labels(ui)
        unlock_ui1010_input(ui)
        local cur_idx = 0
        pcall(function() cur_idx = h:call("get_SelectItemIndex") end)
        local r = rows[(cur_idx or 0) + 1]
        local dtxt = r and r.desc or ""
        if ext.now() < (lobby.note_until or 0) and lobby.note ~= "" then
            dtxt = lobby.note
        end
        set_guide_desc(dtxt)
        return
    end

    -- Main Title Menu mode: insert our NEW "Co-op" row right before Exit, keeping Store intact
    local cur_list = ui:get_field("_SelectItemDataList")
    local cur_arr = cur_list and elements(cur_list) or nil
    if cur_arr == nil or #cur_arr == 0 then return end
    if lobby.orig_types == nil and not lobby.menu_patched then
        local ot = {}
        for i, d in ipairs(cur_arr) do
            ot[i] = d:get_field("_SelectType") or 0
        end
        lobby.orig_types = ot
        lobby.orig_count = #ot
    end

    if cfg.title_coop_menu then
        if not lobby.menu_patched and lobby.orig_types and #lobby.orig_types >= 2 then
            local vals = {}
            local n = #lobby.orig_types
            for i = 1, n - 1 do vals[i] = lobby.orig_types[i] end
            vals[n] = 0
            vals[n + 1] = lobby.orig_types[n]
            lobby.coop_idx = n - 1
            lobby.menu_patched = true
            call_update_items(ui, vals, nil)
        end
        apply_ui1010_labels(ui)
        local cur_idx = -1
        pcall(function() cur_idx = h:call("get_SelectItemIndex") end)
        if lobby.coop_idx ~= nil and cur_idx == lobby.coop_idx then
            set_guide_desc("Play Resident Evil Requiem online co-op with a friend.")
        end
    elseif lobby.menu_patched and lobby.orig_types then
        lobby.menu_patched = false
        lobby.coop_idx = nil
        call_update_items(ui, lobby.orig_types, nil)
    end
end

function lobby.exit(for_launch)
    if not lobby.open then
        if next(lobby.slots) ~= nil then clear_diorama() end
        return
    end
    lobby.open = false
    lobby.rows = {}
    lobby.rows_sig = ""
    clear_diorama()
    apply_diorama_scene(1)
    -- (modified build, fixed in mod8) the title menu is put back as it was before launching too: mod4 left
    -- the lobby's rows in it, the title flow ignored the Continue that loads the host's world and the guest
    -- was started fresh far away, frozen. The menu's texts are blocked only after it's back.
    if not for_launch or me.go == nil then
        local ui = find_ui1010()
        if ui and lobby.orig_types then
            lobby.menu_patched = false
            sync_ui1010_list(ui)
            if lobby.coop_idx ~= nil then
                local h = ui:get_field("_ScrollListHelper")
                if h and lobby.gui_ok() then pcall(h.call, h, "setSelectItemIndex(System.Int32)", lobby.coop_idx) end
            end
            unlock_ui1010_input(ui)
        end
    else
        lobby.ui1010 = nil
    end
    if for_launch then lobby.block_gui(60) end
    send_lobby_state()
end
ext.lobby_close = lobby.exit

function lobby.enter(ui)
    if me.go ~= nil then return false end
    if ui then lobby.ui1010 = ui end
    if lobby.open then return true end
    clear_diorama()
    lobby.open = true
    lobby.rows = {}
    lobby.rows_sig = ""
    lobby.friends = nil
    lobby.friends_t = 0
    local u = find_ui1010()
    if u then
        sync_ui1010_list(u)
        local h = u:get_field("_ScrollListHelper")
        if h and lobby.gui_ok() then pcall(h.call, h, "setSelectItemIndex(System.Int32)", 0) end
    end
    send_lobby_state()
    return true
end

function lobby.launch_continue()
    local tfc = ext.title_controller and ext.title_controller()
    if tfc == nil then return false end
    lobby.exit(true)
    pcall(tfc.call, tfc, "onContinue")
    return true
end

function lobby.launch_load()
    local tfc = ext.title_controller and ext.title_controller()
    if tfc == nil then return false end
    lobby.exit(false)
    -- (modified build) a frame later: the menu was rebuilt and torn down in the same step (title crash)
    ext.later(function()
        local t2 = ext.title_controller and ext.title_controller()
        if t2 then pcall(t2.call, t2, "onLoadGame") end
    end)
    return true
end

function lobby.launch_new()
    local tfc = ext.title_controller and ext.title_controller()
    if tfc == nil then return false end
    lobby.exit(false)
    ext.later(function()
        local t2 = ext.title_controller and ext.title_controller()
        if t2 then pcall(t2.call, t2, "onNewGame") end
    end)
    return true
end

local function find_joint_idx(appear, name)
    for i, nm in ipairs(appear.names or {}) do
        if nm == name then return i end
    end
    return nil
end

local function ensure_slot(idx, tag, kind)
    local slot = lobby.slots[idx]
    if slot and slot.kind == kind then return slot end
    destroy_slot(slot)
    local spec = IDLE_PRESETS[kind] or IDLE_PRESETS.cp_A100
    local pup = ext.Puppet.new(tag, spec.appear)
    slot = {
        kind = spec.appear.kind,
        spec = spec,
        pup = pup,
        j = {},
        spine_idx = find_joint_idx(spec.appear, "Spine_1"),
        head_idx = find_joint_idx(spec.appear, "Head_0"),
    }
    for i, q in ipairs(spec.j) do slot.j[i] = q end
    lobby.slots[idx] = slot
    return slot
end

local function yaw_quat(dx, dz)
    local a = math.atan(dx, dz) * 0.5
    return Quaternion.new(math.cos(a), 0, math.sin(a), 0)
end

local function camera_basis(dc, apply_cam)
    local mcam = dc:get_field("_MainCamera")
    if mcam == nil then return nil end
    if lobby.cam == nil then
        lobby.cam = mcam
        local cgo = mcam:call("get_GameObject")
        local tr = cgo:call("get_Transform")
        local ok_v, vv = pcall(mcam.call, mcam, "get_VerticalEnable")
        lobby.saved_cam = {
            pos = tr:call("get_Position"),
            rot = tr:call("get_Rotation"),
            fov = mcam:call("get_FOV"),
            vert = ok_v and vv or nil,
        }
        lobby.dof = cgo:call("getComponent(System.Type)", sdk.typeof("via.render.DepthOfField"))
        lobby.mb = cgo:call("getComponent(System.Type)", sdk.typeof("via.render.MotionBlur"))
    end
    -- Dedicated open studio stage bay (separate from the main menu desk diorama at x=12..14)
    local cpos = Vector3f.new(10.55, 1.15, 0.30)
    local look = Vector3f.new(-1, 0, 0)
    local fov = 54.0
    if lobby.scene_idx == 2 then
        cpos = Vector3f.new(10.10, 1.24, 1.35)
        look = Vector3f.new(6.60 - cpos.x, 0, -0.22 - cpos.z):normalized()
        fov = 52.0
    end
    local q_cam = yaw_quat(-look.x, -look.z)
    if apply_cam ~= false then
        local mtr = lobby.cam:call("get_GameObject"):call("get_Transform")
        mtr:call("set_Position", cpos)
        mtr:call("set_Rotation", q_cam)
        pcall(lobby.cam.call, lobby.cam, "set_VerticalEnable", true)
        lobby.cam:call("set_FOV", fov)
        if lobby.dof then pcall(lobby.dof.call, lobby.dof, "set_Enabled", false) end
        if lobby.mb then pcall(lobby.mb.call, lobby.mb, "set_Enabled", false) end
    end
    local q_char = yaw_quat(1, 0) -- face +X straight toward the dedicated stage camera
    return cpos, look, q_char
end

ext.lobby_late = function()
    if not lobby.open or me.go ~= nil then return end
    local dc = find_diorama()
    if dc then pcall(camera_basis, dc, true) end
end

local function drive_slot(slot, pos, q_char, t_now, phase)
    if slot == nil or slot.pup == nil then return end
    slot.pup:build_step()
    if slot.pup.state ~= "ready" then return end
    local spec = slot.spec
    local w = math.sin(t_now * 2.1 + phase)
    if slot.spine_idx then
        local b = 0.008 * w
        slot.j[slot.spine_idx] = spec.j[slot.spine_idx] * Quaternion.new(math.cos(b), math.sin(b), 0, 0)
    end
    if slot.head_idx then
        local h = -0.005 * w
        slot.j[slot.head_idx] = spec.j[slot.head_idx] * Quaternion.new(math.cos(h), math.sin(h), 0, 0)
    end
    local hip = Vector3f.new(spec.hip.x, spec.hip.y + 0.003 * w, spec.hip.z)
    local pose = { j = slot.j, root = spec.root, hip = hip }
    slot.pup:apply(pos, q_char, pose, pose, 0)
    slot.pup:set_visible(true)
end

ext.lobby_tick = function(t_now)
    if me.go ~= nil then
        if lobby.open then lobby.exit(true) end
        return
    end
    local ui = find_ui1010()
    if ui then sync_ui1010_list(ui) end
    if not lobby.open then return end
    if ext.fresh and (ext.fresh.phase == "loading_world" or ext.fresh.phase == "starting") then
        lobby.exit(true)
        return
    end
    -- Handle Left/Right stepping directly inside native UI1010 rows
    if ui and t_now >= lobby.last_nav_t and _G.reframework then
        local okl, kl = pcall(function() return _G.reframework:is_key_down(0x25) or _G.reframework:is_key_down(0x41) end)
        local okr, kr = pcall(function() return _G.reframework:is_key_down(0x27) or _G.reframework:is_key_down(0x44) end)
        local dir = (okr and kr) and 1 or ((okl and kl) and -1 or 0)
        if dir ~= 0 then
            lobby.last_nav_t = t_now + 0.22
            local h = ui:get_field("_ScrollListHelper")
            local cur_idx = h and h:call("get_SelectItemIndex") or 0
            local r = lobby.rows[(cur_idx or 0) + 1]
            if r and r.step then
                pcall(ui.call, ui, "triggerGuiSound", 0x9E75334F)
                r.step(dir)
                sync_ui1010_list(ui)
            end
        end
    end

    local key = tostring(cfg.char_pref) .. "|" .. tostring(cfg.perspective) .. "|" .. tostring(lobby.open)
    if key ~= lobby.last_key or t_now - lobby.last_send >= 2.0 then
        send_lobby_state()
    end
    local dc = find_diorama()
    if dc == nil then return end
    local cpos, _, q_char = camera_basis(dc, true)
    if cpos == nil then return end
    ensure_stage_lights()
    local max_p = ext.MAX_PLAYERS or 4
    local slot_pos = {
        Vector3f.new(6.65, 0.0, 0.62),
        Vector3f.new(6.62, 0.0, 0.04),
        Vector3f.new(6.59, 0.0, -0.54),
        Vector3f.new(6.56, 0.0, -1.12),
    }
    local p1_kind = cfg.char_pref == "cp_A000" and "cp_A000" or "cp_A100"
    local p1_pos = slot_pos[1]
    local s1 = ensure_slot(1, "lobby_p1", p1_kind)
    drive_slot(s1, p1_pos, q_char, t_now, 0.0)
    lobby.card_pos[1] = p1_pos + Vector3f.new(0, 1.85, 0)

    local remotes = remote_lobby_partners()
    for i = 2, max_p do
        local pos = slot_pos[i]
        lobby.card_pos[i] = pos + Vector3f.new(0, 1.85, 0)
        local rp = remotes[i - 1]
        if rp then
            local lc = rp.peer and rp.peer.lobby and rp.peer.lobby.char or "auto"
            local def_k = (i % 2 == 0) and (p1_kind == "cp_A100" and "cp_A000" or "cp_A100") or p1_kind
            local pk = (lc == "cp_A000" or lc == "cp_A100") and lc or def_k
            local slot = ensure_slot(i, "lobby_p" .. tostring(i), pk)
            drive_slot(slot, pos, q_char, t_now, (i - 1) * 1.1)
        else
            lobby.slots[i] = destroy_slot(lobby.slots[i])
        end
    end
end

local function draw_card_at(wpos, top_line, sub_line, accent_col, active)
    local sp = wpos and draw.world_to_screen(wpos)
    if sp == nil then return end
    local w = math.max(#top_line, #sub_line) * 7.2 + 16
    w = math.max(150, math.min(280, w))
    local x = sp.x - w * 0.5
    local y = sp.y - 40
    pcall(draw.filled_rect, x, y, w, 38, 0x640D0E12)
    pcall(draw.filled_rect, x, y + 18, w, 1, active and accent_col or 0xAA707684)
    draw.text(top_line, sp.x - #top_line * 3.5, y + 2, accent_col)
    draw.text(sub_line, sp.x - #sub_line * 3.5, y + 22, active and 0xFFF2ECE4 or 0xFFB0B4BE)
end

ext.lobby_draw = function()
    if not lobby.open or me.go ~= nil then return end
    local max_p = ext.MAX_PLAYERS or 4
    local st = ext.session and ext.session.status or (net and net.status())
    local in_l = st and st.state == "in_lobby"
    local is_host = in_l and st.is_host
    local my_name = net and net.my_name() or "You"
    local p1_kind = cfg.char_pref == "cp_A000" and "cp_A000" or "cp_A100"
    local s1 = lobby.slots[1]
    local h1 = s1 and s1.pup and s1.pup.state == "ready" and s1.pup:head_position()
    local pos1 = h1 and (h1 + Vector3f.new(0, 0.28, 0)) or lobby.card_pos[1]
    local role1 = cfg.char_pref == "auto" and "GRACE" or char_title(p1_kind)
    local tag1 = my_name .. (is_host and " (host)" or " (you)")
    draw_card_at(pos1, role1, tag1, 0xFFEAEAEA, true)

    local remotes = remote_lobby_partners()
    for i = 2, max_p do
        local rp = remotes[i - 1]
        local slot = lobby.slots[i]
        local head = slot and slot.pup and slot.pup.state == "ready" and slot.pup:head_position()
        local pos = head and (head + Vector3f.new(0, 0.28, 0)) or lobby.card_pos[i]
        if rp then
            local peer = rp.peer
            local lc = peer and peer.lobby and peer.lobby.char or "auto"
            local role = lc == "auto" and char_title(slot and slot.kind or "cp_A000") or char_title(lc)
            local pname = (rp.m.name and rp.m.name ~= "") and rp.m.name or tostring(rp.m.id)
            local p_host = in_l and st.owner and rp.m.id == st.owner
            local rtxt = p_host and " (Host)" or ((peer and peer.lobby and peer.lobby.ready) and " (Ready)" or "")
            draw_card_at(pos, role, pname .. rtxt, 0xFFEAEAEA, true)
        elseif i == #remotes + 2 then
            local occ = 1 + #remotes
            local label = (i % 2 == 0) and "LEON" or "GRACE"
            draw_card_at(pos, label, string.format("Waiting (%d/%d)...", occ, max_p), 0xFFA0A4AC, false)
        end
    end
end

ext.hud_draw = function()
    if me.go == nil or not cfg.partner_hud then return end
    if in_cutscene and in_cutscene() then return end
    local remote = {}
    for id, p in pairs(ext.peers or {}) do
        if id ~= LOOPBACK_ID then remote[#remote + 1] = p end
    end
    if #remote == 0 then return end
    table.sort(remote, function(a, b) return tostring(a.name or "") < tostring(b.name or "") end)
    local sw = disp_size()
    local w, h = 236, 54
    local x0, y0 = sw - w - 28, 28
    for i, p in ipairs(remote) do
        local y = y0 + (i - 1) * (h + 8)
        local last = p.snaps and p.snaps[#p.snaps] or nil
        local hp = last and last.hp or 0
        local hp_max = last and last.hp_max or 0
        local frac = hp_max > 0 and math.max(0, math.min(1, hp / hp_max)) or 0
        local flags = last and last.flags or 0
        local down = (flags & (FLAG_DOWN | 1024)) ~= 0
        local grabbed = (flags & FLAG_GRABBED) ~= 0
        local kind = p.appear and p.appear.kind or ""
        pcall(draw.filled_rect, x0, y, w, h, 0x90101216)

        local title = (p.name and p.name ~= "" and p.name or "Partner") .. " [" .. char_short(kind) .. "]"
        draw.text(title, x0 + 10, y + 6, 0xFFF2ECE4)
        local status_txt, status_col
        if down then
            status_txt, status_col = "DOWN", 0xFF4040FF
        elseif grabbed then
            status_txt, status_col = "GRABBED", 0xFF40A8FF
        elseif hp_max > 0 then
            status_txt, status_col = string.format("%d%%", math.floor(frac * 100 + 0.5)), 0xFFDCDCDC
        else
            status_txt, status_col = (p.rtt and string.format("%d ms", math.floor(p.rtt * 1000)) or "SYNC"), 0xFFB0B8C8
        end
        draw.text(status_txt, x0 + w - 10 - #status_txt * 7, y + 6, status_col)

        local bx, by, bw, bh = x0 + 10, y + 25, w - 20, 6
        pcall(draw.filled_rect, bx, by, bw, bh, 0x80282C34)
        if hp_max > 0 and frac > 0 then
            local bar_col = down and 0xFF4040DC or (frac > 0.5 and 0xFFEAEAEA or (frac > 0.25 and 0xFF40B4EC or 0xFF4040EC))
            pcall(draw.filled_rect, bx, by, math.max(2, bw * frac), bh, bar_col)
        end

        if p.chapter and p.chapter ~= "" and me.chapter ~= "" and p.chapter ~= me.chapter then
            draw.text(p.chapter, x0 + 10, y + 36, 0xFF9EA6B8)
        elseif p.rtt then
            draw.text(string.format("%d ms", math.floor(p.rtt * 1000)), x0 + 10, y + 36, 0xFF8C94A4)
        end
    end
end

ext.lobby_ui = nil
ext.lobby_reset = function()
    lobby.exit(false)
end
ext.lobby_refresh_menu = function()
    local ui = find_ui1010()
    if ui then sync_ui1010_list(ui) end
end

local T_UI1010 = sdk.find_type_definition("app.UI1010GuiBehavior")
if T_UI1010 then
    local pending_ui = nil
    local m1 = T_UI1010:get_method("updateScrollListItem(via.gui.SelectItem[])")
    if m1 then
        sdk.hook(m1, function(args)
            pending_ui = sdk.to_managed_object(args[2])
            if lobby.open and me.go == nil then
                return sdk.PreHookResult.SKIP_ORIGINAL
            end
        end, function(retval)
            if pending_ui then
                lobby.gui_text = {} -- the game rewrote the rows: ours go on again
                apply_ui1010_labels(pending_ui)
                pending_ui = nil
            end
            return retval
        end)
    end
    local m2 = T_UI1010:get_method("updateItems(app.GuiTitleSelectType[], app.GuiTitleSelectType, System.Boolean)")
    if m2 then
        sdk.hook(m2, function(args)
            if not lobby.internal_upd then
                lobby.orig_types = nil
                lobby.menu_patched = false
                lobby.coop_idx = nil
            end
        end, nil)
    end

    local force_dec = false
    local md = T_UI1010:get_method("isSelectItemDecidable(System.Int32)")
    if md then
        sdk.hook(md, function(args)
            force_dec = false
            if lobby.open then force_dec = true return end
            if not cfg.title_coop_menu or me.go ~= nil or lobby.coop_idx == nil then return end
            local idx = sdk.to_int64(args[3]) & 0xFFFFFFFF
            if idx == lobby.coop_idx then force_dec = true end
        end, function(retval)
            if force_dec then force_dec = false return sdk.to_ptr(1) end
            return retval
        end)
    end

    local function on_item_decided(args)
        if me.go ~= nil then return end
        local ui = sdk.to_managed_object(args[2])
        local cb = args[3] and sdk.to_managed_object(args[3])
        if ui == nil or cb == nil then return end
        local ok, idx = pcall(cb.call, cb, "get_SelectIndex")
        if not ok or idx == nil then return end
        local t_now = ext.now()
        if lobby.open then
            if t_now - (lobby.last_dec_t or 0) < 0.12 then
                unlock_ui1010_input(ui)
                return sdk.PreHookResult.SKIP_ORIGINAL
            end
            lobby.last_dec_t = t_now
            local r = lobby.rows[idx + 1]
            unlock_ui1010_input(ui)
            if r and r.action then
                pcall(ui.call, ui, "triggerGuiSound", 0x9E75334F)
                ext.later(function()
                    r.action()
                    local u = find_ui1010()
                    if u and lobby.open then sync_ui1010_list(u) end
                    if u then unlock_ui1010_input(u) end
                end)
            end
            return sdk.PreHookResult.SKIP_ORIGINAL
        end
        if not cfg.title_coop_menu or lobby.coop_idx == nil then return end
        if idx == lobby.coop_idx then
            unlock_ui1010_input(ui)
            if t_now - (lobby.last_dec_t or 0) >= 0.12 then
                lobby.last_dec_t = t_now
                pcall(ui.call, ui, "triggerGuiSound", 0x9E75334F)
                ext.later(function()
                    lobby.enter(ui)
                    local u = find_ui1010()
                    if u then unlock_ui1010_input(u) end
                end)
            end
            return sdk.PreHookResult.SKIP_ORIGINAL
        end
    end
    for _, sig in ipairs({
        "<setupScrollListHelper>b__9_0(app.GuiFluentScrollListHelper.CallbackArgs)",
        "onSelectItemDecided(app.GuiFluentScrollListHelper.CallbackArgs)",
    }) do
        local m = T_UI1010:get_method(sig)
        if m then sdk.hook(m, on_item_decided, nil) end
    end

    local function on_item_canceled(args)
        if lobby.open and me.go == nil then
            local ui = sdk.to_managed_object(args[2])
            unlock_ui1010_input(ui)
            ext.later(function()
                lobby.exit(false)
                local u = find_ui1010()
                if u then unlock_ui1010_input(u) end
            end)
            return sdk.PreHookResult.SKIP_ORIGINAL
        end
    end
    for _, sig in ipairs({
        "<setupScrollListHelper>b__9_1(app.GuiFluentScrollListHelper.CallbackArgs)",
        "onSelectItemCanceled",
    }) do
        local m = T_UI1010:get_method(sig)
        if m then sdk.hook(m, on_item_canceled, nil) end
    end
end

local T_DIORAMA = sdk.find_type_definition("app.TitleDioramaControllerV2")
if T_DIORAMA then
    local pending_dc = nil
    local mu = T_DIORAMA:get_method("update")
    if mu then
        sdk.hook(mu, function(args)
            pending_dc = (lobby.open and me.go == nil) and sdk.to_managed_object(args[2]) or nil
        end, function(retval)
            if pending_dc then
                pcall(camera_basis, pending_dc, true)
                pending_dc = nil
            end
            return retval
        end)
    end
end

local T_TFC = sdk.find_type_definition("app.TitleFlowController")
if T_TFC then
    for _, mname in ipairs({ "onContinue", "onLoadGame", "onNewGame" }) do
        local mt = T_TFC:get_method(mname)
        if mt then
            sdk.hook(mt, function()
                if lobby.open then lobby.exit(true) end
                lobby.block_gui(60) -- the title menu goes away now: no more writes into it
            end, nil)
        end
    end
end
end)()

-------------------------------------------------------------------------------------------------
-- menu
-------------------------------------------------------------------------------------------------
local ui = { join_id = "", friends = nil, friends_t = 0 }

-- (mod60) The menu: a window of its own next to REFramework's (shown while Insert is open), in four pages: Play, Fix,
-- Options, More. Each push of a color or style is taken back in the same place, also when something in between fails.
do
local GREEN, YELLOW, GREY, RED = 0xFF80E080, 0xFF60D0FF, 0xFFA0A0A0, 0xFF6060FF -- (AABBGGRR)

local function line_h()
    local ok, v = pcall(imgui.calc_text_size, "Ag")
    return ok and v and v.y or 16
end

-- a big button; w: its width (-1: the whole line)
local function big(label, w)
    return imgui.button(label, Vector2f.new(w or -1, line_h() * 1.9))
end

-- big buttons side by side, sharing the line: { { label, function }, ... }
local function row(list)
    local w = (imgui.get_window_size().x - 32 - 8 * (#list - 1)) / #list
    for i, b in ipairs(list) do
        if i > 1 then imgui.same_line() end
        if big(b[1], math.max(40, math.floor(w))) then b[2]() end
    end
end

local function hint(text) imgui.text_colored(text, GREY) end

-- one folded section; always closed again, also when something in it fails
local function section(label, fn)
    if not imgui.tree_node(label) then return end
    local ok, err = pcall(fn)
    imgui.tree_pop()
    if not ok then log.warn(TAG .. "menu: " .. label .. ": " .. tostring(err)) end
end

local function option(label, key, after)
    local c, v = imgui.checkbox(label, cfg[key] == true)
    if not c then return end
    cfg[key] = v
    save_cfg()
    if after then after(v) end
end

local function draw_partners(st)
    local shown = false
    for _, p in pairs(peers) do
        shown = true
        local where, col = "loading", YELLOW
        if (p.chapter or "") ~= "" then
            if p.chapter == me.chapter then where, col = "with you", GREEN else where = "in another area (" .. p.chapter .. ")" end
        end
        imgui.text_colored(string.format("%s: %s%s", p.name, where, p.rtt and string.format("   %d ms", math.floor(p.rtt * 1000)) or ""), col)
    end
    if not shown then
        imgui.text_colored(#(st.members or {}) > 1 and "Connecting to your partner..." or "Waiting for your partner to join", YELLOW)
    end
end

local function draw_session(st)
    if ext.fresh_hold and ext.fresh_hold() and me.go ~= nil then
        imgui.text_colored("CO-OP PAUSED: you joined while your own save is loaded.", 0xFF4090FF)
        imgui.text_colored("Join from the Main Menu to load the host's world (your saves stay untouched).", 0xFF4090FF)
        if imgui.button("Return to Main Menu & Join Host Fresh") and ext.fresh_return_to_title then
            ext.fresh_return_to_title()
        end
    elseif not st.is_host and cfg.fresh_join and me.go == nil and ext.fresh then
        local ph = ext.fresh.phase
        local st_txt = ph == "await_world" and (ext.fresh.parts
                and string.format("Getting host's world (%d%%)...", ext.fresh.parts.got * 100 // math.max(1, ext.fresh.parts.total))
                or "Getting host's world...")
            or ph == "loading_world" and "Loading host's world..."
            or ph == "starting" and "Starting co-op playthrough..."
            or ph == "asked" and "Waiting for host to be in-game..."
            or (ext.fresh.title and "Connecting to host..." or "Wait at Main Menu to join fresh...")
        imgui.text_colored(st_txt, 0xFF80FFFF)
    end
    draw_partners(st)
    imgui.spacing()
    local held = ext.fresh_hold and ext.fresh_hold()
    local apart = false
    for _, p in pairs(peers) do
        if (p.chapter or "") ~= "" and p.chapter ~= me.chapter then apart = true end
    end
    -- (modified build) menu buttons that change the game run in the game's update (ext.later), not from the UI
    if not held and next(peers) ~= nil then
        if apart then
            if big("Go to partner's chapter") then say("%s", go_to_partner_chapter()) end
        elseif me.go then
            if big("Teleport to partner") and not ext.chain_says_wait() then ext.later(function() say("%s", teleport_to_partner()) end) end
        end
    end
    local function leave()
        send_ctrl(string.pack("<B", MSG_BYE))
        session.left, session.rj, cfg.last_host = true, nil, ""
        save_cfg()
        net.leave()
    end
    if st.direct then
        row({ { "Leave", leave } })
        imgui.text("Direct session (" .. (st.is_host and "you host it" or ("host " .. tostring(st.direct_addr))) .. "), "
            .. #st.members .. " player(s)")
        if st.is_host then
            local port = tostring(st.direct_addr):match(":(%d+)$") or tostring(cfg.direct_port)
            for i, a in ipairs(ext.direct_addrs()) do
                if i > 4 then break end
                if imgui.button("Copy " .. a .. ":" .. port) then
                    sdk.copy_to_clipboard(a .. ":" .. port)
                    say("address %s:%s copied", a, port)
                end
            end
        end
    else
        row({ { "Invite friends", function() net.invite() end }, { "Leave", leave } })
    end
    if me.go then
        section("Give items to my partner", function()
            hint("Also in the game's inventory: pick an item, then 'Give to partner'.")
            if imgui.button("Refresh my items") then
                ext.later(function()
                    local okl, l = pcall(ext.give.items)
                    ext.give_list = okl and l or {}
                    if not okl then say("couldn't read your items: %s", tostring(l)) end
                end)
            end
            for i, e in ipairs(ext.give_list or {}) do
                if i > 30 then break end
                if imgui.button("Give##gv" .. i) then
                    ext.give.drop(e)
                    ext.give_list = nil -- read again after (the stack is gone)
                end
                imgui.same_line()
                imgui.text(string.format("%s x%d", tostring(e.name), e.count or 0))
            end
            if ext.give_list and #ext.give_list == 0 then imgui.text("Nothing giveable (healing, ammo, materials, subweapons).") end
        end)
    end
end

local function draw_join()
    if session.rj then
        imgui.text("Reconnecting...")
        imgui.same_line()
        if imgui.button("Stop") then session.rj, session.left, cfg.last_host = nil, true, "" save_cfg() end
    end
    row({
        { "Host a co-op session", function()
            session.left, session.rj = false, nil
            net.host(ext.MAX_PLAYERS or 4, cfg.public_lobby and 2 or 1)
        end },
        { "Refresh friends", function() ui.friends = net.friends() end },
    })
    if ui.friends == nil then ui.friends = net.friends() end
    imgui.spacing()
    -- (the main menu has its own entry for it, unless that's turned off)
    if me.go == nil and ext.lobby and not cfg.title_coop_menu then
        if imgui.button(ext.lobby.open and "Close Title Co-op Lobby" or "Open Title Co-op Lobby") then
            ext.later(function() if ext.lobby.open then ext.lobby.exit(false) else ext.lobby.enter() end end)
        end
    end
    if ui.friends and #ui.friends > 0 then
        imgui.text("Friends playing RE Requiem:")
        for _, f in ipairs(ui.friends) do
            if f.lobby ~= "" then
                if imgui.button("Join " .. f.name .. "##" .. f.id) then
                    ext.join_friend(f)
                end
            else
                imgui.text("  " .. f.name .. " (not hosting)")
            end
        end
    else
        imgui.text("No friends in RE Requiem right now.")
    end
    section("Join another way (lobby ID, LAN, Radmin VPN)", function()
        local changed, v = imgui.input_text("Lobby ID", ui.join_id)
        if changed then ui.join_id = v end
        imgui.same_line()
        if imgui.button("Join by ID") and ui.join_id ~= "" then
            if not ext.join_any(ui.join_id) then say("not a lobby ID or an IP address: %s", ui.join_id) end
        end
        if net.direct_host then
            imgui.separator()
            imgui.text("Without Steam: LAN, Radmin VPN, Hamachi, ZeroTier or an open UDP port")
            local addrs = ext.direct_addrs()
            imgui.text("Your addresses: " .. (#addrs > 0 and table.concat(addrs, ", ") or "?") .. "   (Radmin VPN: 26.x.x.x)")
            local cpp, vpp = imgui.input_text("UDP port (host)", tostring(cfg.direct_port))
            if cpp then
                local n = tonumber(vpp)
                if n and n >= 1024 and n <= 65535 then cfg.direct_port = math.floor(n) save_cfg() end
            end
            local cn, vn = imgui.input_text("Your name (empty: Steam or Windows name)", cfg.direct_name)
            if cn then cfg.direct_name = vn save_cfg() end
            if imgui.button("Host a direct session") then
                local _, msg = ext.host_direct()
                say("%s", msg)
            end
            local ca, va = imgui.input_text("Host's address", cfg.direct_addr)
            if ca then cfg.direct_addr = va save_cfg() end
            imgui.same_line()
            if imgui.button("Join by address") then
                if not ext.join_any(cfg.direct_addr) then say("not an IP address: %s", cfg.direct_addr) end
            end
        end
    end)
end

-- what to press when something goes wrong: each with what it's for
local function draw_fixes(st)
    local wait = function() return ext.chain_says_wait() end
    if big("Unstick my controls") and ext.unlock_stuck_player and not wait() then
        ext.later(ext.unlock_stuck_player)
        say("your controls: input locks let go")
    end
    hint("I can't move, but the menu opens.")
    if me.go and st.state == "in_lobby" and big("We opened it and it didn't open (door, elevator)") then -- (mod70)
        ext.later(function() ext.try("half-done gimmick error", ext.half_by_hand) end)
    end
    hint("Stand right at it. It may stay shut: then load the save from before it.")
    if big("Fix black screen") and ext.black_fix and not wait() then ext.black_fix() end -- (mod45)
    hint("I hear the game but see nothing.")
    if me.go and big("My flashlight doesn't turn on") then ext.later(function() ext.torch_fix("by hand") end) end -- (mod63)
    hint("Press it, then switch the flashlight on as usual.")
    if me.go and big("A weapon I carry isn't in the weapon wheel") then -- (mod69)
        ext.later(function() pcall(ext.sync_weapons) ext.try("weapon wheel error", ext.wheel_fix, true) end)
    end
    hint("It's done by itself; this is for one you took out of the wheel.")
    if st.state == "in_lobby" then
        if ext.story_force and st.is_host then
            if big("Mission stuck: move it on one step (host)") and not wait() then ext.story_force() end -- (mod54)
            hint("We did everything and nothing happens. Wait 30 s first.")
        end
        if big("Take my partner's story progress") and ext.check then
            -- (mod17) the partner must be in the game, not still loading
            say("story: %s", ext.check.request("take"))
        end
        hint("My partner is further on, or a scene didn't play for me.")
        if ext.arms_ask and me.go then
            if big("I'm missing things: weapons, flashlight, bag size (from my partner)") then ext.arms_ask() end -- (mod58)
        end
    end
    imgui.spacing()
    if me.go then
        section("Recover a lost key item", function()
            imgui.text("Only for a key item lost to a disconnect. Type part of its name.")
            if ext.key_list == nil then
                if imgui.button("Load key item list") then ext.later(function() pcall(ext.load_key_list) end) end
            else
                local ch, txt = imgui.input_text("Search", ext.key_filter or "")
                if ch then ext.key_filter = txt end
                local f = (ext.key_filter or ""):lower()
                local shown = 0
                for _, k in ipairs(ext.key_list) do
                    if f == "" or k.low:find(f, 1, true) then
                        shown = shown + 1
                        if shown > 40 then imgui.text("... (type more to narrow it)") break end
                        if imgui.button("Find##" .. k.id) then ext.later(function() pcall(ext.find_key, k.id) end) end
                        imgui.same_line()
                        if imgui.button("Give##" .. k.id) then ext.later(function() pcall(ext.give_key, k.id) end) end
                        imgui.same_line()
                        imgui.text(k.label .. "  (" .. k.id .. ")")
                    end
                end
                if shown == 0 then imgui.text("No key item matches.") end
            end
        end)
    end
    if st.state == "in_lobby" then
        if ext.cut then
            section("Play a cutscene again (one that didn't play here)", function()
                imgui.text("Newest first. Only this chapter. Play the one that was missing, once.")
                local list = ext.cut.load_seen()
                local shown = 0
                for i = #list, 1, -1 do
                    local e = list[i]
                    -- (mod46) one from an earlier run may come after the loaded save: played, it breaks the story
                    if e.chapter == me.chapter and (e.run == ext.cut.RUN or ext.cut.show_old) then
                        shown = shown + 1
                        if imgui.button("Play##cut" .. i) then ext.later(function() ext.cut_play_saved(e) end) end
                        imgui.same_line()
                        imgui.text(string.format("%s  %s  (seen by %s)", tostring(e.t), tostring(e.label), tostring(e.who)))
                    end
                end
                if shown == 0 then imgui.text("None recorded in this chapter since you started the game.") end
                local ch, v = imgui.checkbox("Older sessions too (a scene from later in the story breaks it)", ext.cut.show_old == true)
                if ch then ext.cut.show_old = v end
            end)
        end
        if me.go and ext.near_gimmicks then
            section("Redo a lock/slot next to me (its scene never played)", function()
                imgui.text("Stand right at the lock / slot. Lock it again, then use the item on it again.")
                imgui.text_colored("Don't lock DOORS: only the slot / lock where the item goes. 'Open' undoes it.", 0xFF40C0FF)
                if imgui.button("Look around me") then
                    ext.later(function()
                        local ok, l = pcall(ext.near_gimmicks)
                        ext.near_list = ok and l or {}
                        for i = 1, math.min(3, #ext.near_list) do ext.gim_dump(ext.near_list[i].gc) end -- (mod71)
                        for _, e in ipairs(ext.near_list) do
                            log.info(TAG .. string.format("near: %.1f m %s %s %s%s %s", e.dist, tostring(e.id), tostring(e.kind), tostring(e.name),
                                e.door and " DOOR" or "", table.concat(e.fields, " ")))
                        end
                    end)
                end
                for i, e in ipairs(ext.near_list or {}) do
                    if i > 15 then break end
                    if imgui.button("Lock again##g" .. i) then ext.later(function() pcall(ext.relock_gimmick, e.gc) end) end
                    imgui.same_line()
                    if imgui.button("Open##g" .. i) then ext.later(function() pcall(ext.unlock_gimmick, e.gc) end) end
                    imgui.same_line()
                    imgui.text(string.format("%.1f m  %s%s  %s  %s  %s", e.dist, e.door and "[DOOR] " or "", tostring(e.name),
                        tostring(e.id):sub(1, 8), tostring(e.kind), table.concat(e.fields, " ")))
                end
            end)
        end
    end
end

local function draw_options()
    section("Partner: look and sound", function()
        option("Name tags", "nametags")
        option("Partner HUD card (top-right)", "partner_hud")
        option("Show your partner on the map and at the screen edge", "partner_marker")
        do -- (mod63)
            local c, v = imgui.slider_float("Partner's flashlight brightness (only on your screen)", cfg.torch_level, 0.0, 1.0)
            if c then cfg.torch_level = v save_cfg() end
        end
        option("Partner's muzzle flash and gun sounds", "shot_fx", function(v) if v then ext.gunfx.again() end end)
        option("Partner's bullets: a short line to where they land", "shot_trail")
        option("Partner's footsteps and body sounds", "body_sounds")
    end)
    section("Game rules", function()
        option("Go down instead of dying while your partner is with you", "revive")
        option("Down too long: come to next to your partner", "respawn_at_partner")
        option("Ammo, healing and materials: each player picks up their own", "pickups_for_both")
        option("Skip cutscenes together", "skip_together")
        option("Cutscenes: come to my partner and watch it together", "cut_gather2")
        option("Host runs all enemies (they won't chase the guest)", "host_runs_all")
    end)
    section("Joining and saving", function()
        option("Join my friend's session by itself (at the main menu)", "auto_join")
        option("Host again when I load a save (if I hosted in the last 24 h)", "auto_host")
        option("Anyone with the ID can join", "public_lobby")
        option("Follow the host to new chapters (guest)", "follow_host")
        option("Load the host's world when I join (guest; my saves stay untouched)", "fresh_join")
        option("Save when the host saves (guest; an autosave)", "save_with_host")
        option("Autosave every 10 min (host; uses the Auto slot, can save mid-mission)", "host_autosave2")
        option("Co-op lobby on Main Menu", "title_coop_menu", function()
            if ext.lobby_refresh_menu then ext.later(ext.lobby_refresh_menu) end
        end)
    end)
    if ext.charsel then
        section("Control mode", function()
            imgui.text("Control mode: " .. tostring(cfg.perspective))
            if imgui.button("Story default##persp_auto") then
                cfg.perspective = "auto" save_cfg()
                ext.later(function() if me.go and ext.apply_perspective then ext.apply_perspective(true) end end)
            end
            imgui.same_line()
            if imgui.button("Third Person##persp_tps") then
                cfg.perspective = "tps" save_cfg()
                ext.later(function() if me.go and ext.apply_perspective then ext.apply_perspective(true) end end)
            end
            imgui.same_line()
            if imgui.button("First Person##persp_fps") then
                cfg.perspective = "fps" save_cfg()
                ext.later(function() if me.go and ext.apply_perspective then ext.apply_perspective(true) end end)
            end
        end)
        if cfg.char_swap then -- (off, the choice does nothing: see cfg)
            section("Character", function()
                local cs = ext.charsel
                local cur_label = me.kind == "cp_A000" and "Leon" or me.kind == "cp_A100" and "Grace" or (me.kind ~= "" and me.kind or "-")
                imgui.text("Character: " .. cur_label .. "   (choice: " .. tostring(cfg.char_pref) .. ")")
                if imgui.button("Story default##char_auto") then
                    cfg.char_pref = "auto" save_cfg()
                    if me.go then cs.request("auto") end
                end
                imgui.same_line()
                if imgui.button("Leon##char_leon") then
                    cfg.char_pref = "cp_A000" save_cfg()
                    if me.go then cs.request("cp_A000") end
                end
                imgui.same_line()
                if imgui.button("Grace##char_grace") then
                    cfg.char_pref = "cp_A100" save_cfg()
                    if me.go then cs.request("cp_A100") end
                end
                if cs.is_swapped and cs.is_swapped() then
                    imgui.text_colored("Non-story character active: story saves are blocked. Click 'Story default' to restore & save.", 0xFF40C0FF)
                elseif cs.status ~= "" then
                    imgui.text(cs.status)
                end
            end)
        end
    end
end

local function draw_details(st)
    imgui.text("You: " .. net.my_name() .. "   player: " .. (me.kind ~= "" and me.kind or "-") .. "   area: " .. (me.chapter ~= "" and me.chapter or "-"))
    local rnames = { [100] = "OK", [3] = "Connecting...", [2] = "Waiting...", [-10] = "Retrying", [-101] = "Failed", [-102] = "Offline" }
    if st.relay_avail and st.relay_avail ~= 0 then imgui.text("Steam relay: " .. (rnames[st.relay_avail] or tostring(st.relay_avail))) end
    if st.state == "in_lobby" then
        if not st.direct then
            imgui.text("Lobby " .. tostring(st.lobby))
            imgui.same_line()
            if imgui.button("Copy lobby ID") then
                sdk.copy_to_clipboard(st.lobby)
                say("lobby ID %s copied", st.lobby)
            end
        end
        for _, p in pairs(peers) do
            imgui.text(string.format("%s: area %s, %s", p.name, tostring(p.chapter), p.puppet and p.puppet.state or "waiting for look"))
        end
        local cnames = { [0] = "Idle", [1] = "Connecting", [2] = "FindingRoute", [3] = "Connected", [4] = "ClosedByPeer", [5] = "Problem" }
        for _, m in ipairs(st.members or {}) do
            if m.id ~= st.me then
                local cs = m.conn_state or 0
                local p2p = cs == 3 and string.format("Connected (%s, %d ms)", m.relayed and "relayed" or "direct", m.ping or -1)
                    or ((cnames[cs] or tostring(cs)) .. ((m.conn_end and m.conn_end ~= 0) and (" end=" .. m.conn_end) or ""))
                imgui.text("P2P (" .. (m.name ~= "" and m.name or m.id) .. "): " .. p2p)
            end
        end
        if (st.send_fail or 0) > 0 then
            imgui.text_colored(string.format("Steam send errors: %d (last EResult %d)", st.send_fail, st.last_send_err or 0), 0xFF6080FF)
        end
    end
    if imgui.button("Check sync with partner") and ext.check then say("sync check: %s", ext.check.request("by hand")) end
    imgui.same_line()
    if imgui.button("Write what holds me (stuck report)") and ext.stuck_report then
        ext.later(function() ext.stuck_report("by hand") end)
    end
    section("Counters", function()
        imgui.text(string.format("net: out %.1f kbit/s, in %.1f kbit/s", stats.tx_kbps, stats.rx_kbps))
        if foes.active then
            imgui.text(string.format("Shared enemies: you run %d, your partner runs %d. Hits sent %d, received %d. Handovers %d.",
                foes.stats.owned, foes.stats.puppets, foes.stats.dmg_sent, foes.stats.dmg_applied, foes.stats.handovers))
        end
        imgui.text(string.format("Doors: sent %d, opened for partner %d. Pickups: sent %d, removed %d.",
            world.stats.doors_sent, world.stats.doors_applied, world.stats.items_sent, world.stats.items_applied))
        imgui.text(string.format("Locks, puzzles, switches: sent %d, applied %d. Keys / items used: sent %d, replayed %d.",
            gim.stats.sent, gim.stats.applied, gim.stats.live_sent, gim.stats.live_applied))
        imgui.text(string.format("Story steps: sent %d, applied %d. Chapter jumps %d.", story.stats.sent, story.stats.applied, story.stats.jumps))
        imgui.text(string.format("Item box: changes sent %d, applied %d. Saves: told partner %d, saved with host %d.",
            box.stats.sent, box.stats.applied, saves.stats.sent, saves.stats.made))
    end)
    section("Sharing (leave it all on)", function()
        option("Share enemies (both players need it on)", "enemy_sync")
        option("Share doors and pickups", "world_sync")
        option("Share locks, puzzles and switches", "gimmick_sync")
        option("Ride elevators together", "elevators")
        option("Share story progress", "story_sync")
        option("Share crafting recipes", "recipe_sync")
        option("Share what enemies drop", "share_drops")
        option("One item box for both players", "box_sync")
    end)
    section("Connection tuning", function()
        local changed, c, v = false, nil, nil
        c, v = imgui.slider_int("Pose updates per second", cfg.send_hz, 5, 30); if c then cfg.send_hz, changed = v, true end
        c, v = imgui.slider_float("Smoothing delay (s)", cfg.interp_delay, 0.05, 0.4); if c then cfg.interp_delay, changed = v, true end
        if changed then save_cfg() end
    end)
    section("Log", function()
        for _, l in ipairs(recent_log) do imgui.text(l) end
    end)
end

local PAGES = { "Play", "Fix", "Options", "More" }

local function draw_all()
    if net == nil then
        imgui.text_colored("re9coop_net.dll is missing from reframework/plugins.", RED)
        return
    end
    local st = session.status or net.status()
    if not st.steam and not st.direct then
        imgui.text_colored("Steam isn't ready: " .. tostring(st.error) .. " (a direct connection works without it)", RED)
    elseif (st.error or "") ~= "" then
        imgui.text_colored(st.error, RED)
    end
    if st.state == "in_lobby" then
        imgui.text_colored(st.is_host and "In a session: you are the host" or "In a session: you are a guest", GREEN)
    elseif st.state == "creating" or st.state == "joining" then
        imgui.text_colored(st.state == "creating" and "Creating the session..." or "Joining...", YELLOW)
    else
        imgui.text_colored("Not in a session", GREY)
    end
    local w = math.max(40, math.floor((imgui.get_window_size().x - 32 - 8 * 3) / 4))
    for i, name in ipairs(PAGES) do
        if i > 1 then imgui.same_line() end
        local on = (ui.page or "Play") == name
        if on then
            imgui.push_style_color(21, Vector4f.new(0.70, 0.16, 0.14, 1.0)) -- (ImGuiCol_Button)
            imgui.push_style_color(22, Vector4f.new(0.80, 0.22, 0.18, 1.0)) -- (hovered)
        end
        local ok, hit = pcall(big, (on and "[ " .. name .. " ]" or name) .. "##page" .. i, w)
        if on then imgui.pop_style_color(2) end
        if ok and hit then ui.page = name end
    end
    imgui.separator()
    -- whatever the page: it's in the way right now
    local stuck = ext.doors_fix and ext.doors_fix.poll() or 0
    if stuck > 0 then
        imgui.text_colored(string.format("%d door(s) here are held by a scene that isn't playing.", stuck), YELLOW)
        if big("Free stuck doors") then ext.doors_fix.run() end
    end
    local page = ui.page or "Play"
    if page == "Fix" then draw_fixes(st)
    elseif page == "Options" then draw_options()
    elseif page == "More" then draw_details(st)
    elseif st.state == "in_lobby" then draw_session(st)
    elseif st.state ~= "creating" and st.state ~= "joining" then draw_join() end
    -- what the last button did
    if recent_log[1] and page ~= "More" then
        imgui.separator()
        hint(recent_log[1])
    end
end

local function menu_error(err)
    if ui.err == tostring(err) then return end
    ui.err = tostring(err)
    log.warn(TAG .. "menu: " .. ui.err)
end

local function draw_window()
    local scr = imgui.get_display_size()
    local lh = line_h()
    local w, h = math.min(lh * 34, scr.x * 0.9), math.min(lh * 36, scr.y * 0.85)
    imgui.set_next_window_size(Vector2f.new(w, h), 4) -- (4: only the first time; moved or resized, it stays so)
    imgui.set_next_window_pos(Vector2f.new(math.max(0, scr.x - w - 40), scr.y * 0.08), 4)
    local vars = 0
    pcall(function()
        local V = imgui.ImGuiStyleVar
        for _, x in ipairs({ { V.WindowRounding, 8.0 }, { V.FrameRounding, 5.0 }, { V.ItemSpacing, Vector2f.new(8, 7) } }) do
            if x[1] then imgui.push_style_var(x[1], x[2]) vars = vars + 1 end
        end
    end)
    -- (the X makes it answer false for a window that was begun all the same: it's ended either way)
    local began, open = pcall(imgui.begin_window, "RE9 Co-op v" .. VERSION .. "###re9coop", true, 0)
    local ok, err = false, open
    if began then
        ok, err = pcall(draw_all)
        imgui.end_window()
    end
    if vars > 0 then imgui.pop_style_var(vars) end
    if not began then error(open, 0) end
    if not ok then menu_error(err) end
    if not open then ui.closed = true end
end

re.on_frame(function()
    if ui.closed or ui.inline or not reframework:is_drawing_ui() then return end
    local ok, err = pcall(draw_window)
    if not ok then -- can't have a window here: inside REFramework's menu, as before
        ui.inline = true
        menu_error(err)
    end
end)

re.on_draw_ui(function()
    section("RE9 Co-op (online) v" .. VERSION, function()
        if ui.inline then draw_all() return end
        if imgui.button(ui.closed and "Open the co-op window" or "Close the co-op window") then ui.closed = not ui.closed end
    end)
end)
end

if net == nil then
    log.warn(TAG .. "re9coop_net.dll not loaded; co-op is off")
else
    say("loaded v%s (net %s)", VERSION, net.version())
end

-- dev hooks for automated tests (harmless in normal play)
_G.re9coop = { peers = function() return peers end, me = me, set_loopback = set_loopback, cfg = cfg, foes = foes,
    teleport_to_partner = teleport_to_partner, world = world, gim = gim, story = story,
    go_to_partner_chapter = go_to_partner_chapter, box = box, saves = saves, gimmick_ctrl = gimmick_ctrl, ext = ext,
    on_ctrl = on_ctrl, charsel = ext.charsel,
    -- what every part of the mod sees in this chapter (for the chapter-by-chapter test)
    selftest = function()
        local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
        local echo = peers[LOOPBACK_ID]
        local r = { chapter = me.chapter, kind = me.kind, player = me.go ~= nil,
            echo = echo and (echo.puppet and echo.puppet.state or "no puppet") or "off",
            enemies = count(foes.index), gimmicks = gim.contexts and #gim.contexts or 0,
            triggers = count(gim.trigger_index(now(), true).by_key), doors = count(world.doors), items = count(world.items),
            boxes = count(box.box_inventories()), weapon = me.weapon_blob and #me.weapon_blob or 0,
            nodeath = ext.life and ext.life.nodeath, cutscene = in_cutscene() }
        local lf = sdk.get_managed_singleton("app.LevelFlowManager")
        local d = lf and lf:get_field("_ProgressiveNumberList")
        r.flows = d and d:get_field("_count") or 0
        local log = {}
        for i = math.max(1, #recent_log - 4), #recent_log do log[#log + 1] = recent_log[i] end
        r.log = log
        return r
    end }

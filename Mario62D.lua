-- name: Mario 62D
-- description: Mario 64 in 2D (optional SMB1-style moveset that also works with 2D off). Move left/right along the rotated slice, A = jump, hold B = run. R / L or C-Left / C-Right rotate the slice, C-Up / C-Down tilt the camera, D-Pad Up / Down zoom, R+L together re-centers. Every player has their own slice. In SMB1 mode, running into a throwable enemy (Bob-omb etc.) kills it, hurts bosses, and landing on Whomps hurts them. The mod menu has sliders and toggles.

------------------------------------------------------------
-- SETTINGS (changeable from the mod menu)
------------------------------------------------------------
local FOV      = 25             -- narrow field of view = almost flat, 2D look
local MIN_DIST = 800
local MAX_DIST = 4500
local MAX_TILT = math.rad(75)

local enabled        = true      -- 2D slice on/off (camera + plane only, NOT the moveset)
local smbMoves       = false     -- SMB1 moveset on/off (works with 2D on OR off)
local fixedControls  = false     -- left/right follow the CURRENT rotated slice
local rotSpeed       = math.rad(0.7) -- radians per frame (slow)
local tiltSpeed      = math.rad(0.8)
local thickness      = 150       -- half-thickness of the slice
local camDist        = 2000      -- camera distance from Mario
local tilt           = math.rad(20) -- camera elevation above horizontal (shows the ground)
local showRotation   = true
local rotationHudX   = 50 -- percent of free screen width (0 = left edge, 100 = right edge)
local rotationHudY   = 35 -- percent of free screen height (0 = top edge, 100 = bottom edge)
local debugMove      = false -- tiny readout: yaw the mod wants vs yaw the game really used
local paperLook      = false     -- Paper Mario look: Mario is a flat cutout (cosmetic only)
local rotSlider      = 7         -- rotation speed menu value (tenths of a degree per frame)
local camSaveTimer   = 0         -- frames until a camera change made in-game is saved

-- Power-up selector is deliberately OFF by default.
local powerupSystem = false
local selectedPowerup = 1 -- 1 = Starman, 2 = Mushroom
local activePowerup = 0   -- legacy HUD/compatibility value
local starActive = false
local starmanTimer = 0
local savedStarColors = nil
local starColorFrame = 0
local lastPowerHealth = 0
local deathBounceTimer = 0
local deathBounceFallTimer = 0
local deathBounceFalling = false
local deathBounceFinishing = false
local deathBounceStarted = false
local powerupHudTimer = 0
local powerupSwapWasDown = false
local powerupSpawnWasDown = false

local PAPER_THIN = 0.08          -- how thin the paper cutout is (1 = normal)

------------------------------------------------------------
-- SAVED SETTINGS (kept between sessions with the mod storage)
------------------------------------------------------------
local function save_setting(key, value)
    if mod_storage_save ~= nil then mod_storage_save(key, tostring(value)) end
end

local function load_bool(key, default)
    if mod_storage_load == nil then return default end
    local s = mod_storage_load(key)
    if s == "true" then return true end
    if s == "false" then return false end
    return default
end

local function load_num(key, default, lo, hi)
    if mod_storage_load == nil then return default end
    local n = tonumber(mod_storage_load(key))
    if n == nil then return default end
    return math.max(lo, math.min(hi, n))
end

local function save_camera()
    save_setting("camTilt", math.floor(math.deg(tilt) + 0.5))
    save_setting("camDist", math.floor(camDist + 0.5))
end

------------------------------------------------------------
-- SMB1 TUNING (all in SM64 units per frame, 30 fps)
------------------------------------------------------------
local SMB = {
    WALK_MAX    = 19,    -- top walking speed
    RUN_MAX     = 31,    -- top speed while B is held
    WALK_ACC    = 1.1,   -- acceleration while walking
    RUN_ACC     = 1.4,   -- acceleration while B is held
    RELEASE_DEC = 1.5,   -- slowing down when the stick is released / B is released
    AIR_ACC     = 1.0,   -- air control (steer, speed up, slow down, reverse)
    -- jump tiers, picked from the ground speed at take-off: slow / walking / running
    JUMP_V      = { 42, 42, 52 },     -- take-off speed
    HOLD_G      = { 2.6, 2.4, 3.2 },  -- gravity while rising AND A is held (higher jump)
    FALL_G      = { 9.0, 7.8, 11.5 }, -- gravity when falling or A was released
    TERM        = 55,                 -- terminal fall speed
    STOMP_V     = 34,    -- bounce after stomping an enemy
    STOMP_HOLD  = 56,    -- bounce after stomping while holding A
}

-- health-based size (SMB1 moveset only): 1 health wedge = 1 hit
local SMALL_WEDGES = 3      -- Mario is small with this many wedges or fewer
local SMALL_Y      = 0.5    -- Y scale while small
local SMALL_HITBOX = 80     -- object hitbox height while small (normal = 160)
local NORMAL_HITBOX = 160

------------------------------------------------------------
-- STATE (everything here belongs to the LOCAL player only; nothing is shared between
-- players, so every player's slice / camera / angle is independent)
------------------------------------------------------------
local angle      = 0     -- slice angle in radians, any value
local ctrlSign   = 1     -- +1 / -1: which way "right" on the stick goes along the slice
local pivotX     = 0     -- the plane always passes through Mario's position
local pivotZ     = 0
local camFocusY  = nil
local camHeld    = false
local hadMarks   = false

-- per-frame steering intent (written in before_mario_update, enforced after the game
-- has processed the stick, see apply_intent)
local intentOn   = false  -- true on frames where the stick is steering Mario along the slice
local intentYaw  = 0      -- s16 world yaw Mario must move toward this frame
local sentX      = 0      -- stick vector we handed to the game this frame
local sentY      = 0
local sentMag    = 0
local camOffset  = 0      -- radians: (yaw the game really adds to the stick) - (slice angle)
local frameCalibrated = false
local overrideHooked  = false

-- SMB1 moveset state (local player)
local lastV        = 0    -- forward speed at the end of the previous frame
local lastVelY     = 0
local lastAction   = 0
local groundTier   = 2    -- jump tier from the last grounded speed
local airMax       = SMB.WALK_MAX
local pipeDown     = false -- stick held DOWN this frame (read before 2D remaps the stick)
local brickCooldown = 0
local physHooked   = false
local sized        = {}   -- [playerIndex] = true while we are scaling that Mario

define_custom_obj_fields({ oSliceOff = 'u32' })
define_custom_obj_fields({
    oM62DType = 'u32',
    oM62DOwner = 'u32',
    oM62DLife = 'u32',
})

local OBJ_LISTS = {
    OBJ_LIST_GENACTOR, OBJ_LIST_PUSHABLE, OBJ_LIST_LEVEL,
    OBJ_LIST_DEFAULT, OBJ_LIST_POLELIKE, OBJ_LIST_DESTRUCTIVE,
}

local C_MASK = U_CBUTTONS | D_CBUTTONS | L_CBUTTONS | R_CBUTTONS

------------------------------------------------------------
-- SMB1 MOVE SET: every fancy SM64 move becomes a plain jump or is blocked
------------------------------------------------------------
local TO_JUMP = {}
local BLOCKED = {}
local GROUND_ACTS = {}
local AIR_ACTS = {}
local function map_action(tbl, act, value)
    if act ~= nil then tbl[act] = value end
end

map_action(TO_JUMP, ACT_DOUBLE_JUMP, ACT_JUMP)
map_action(TO_JUMP, ACT_TRIPLE_JUMP, ACT_JUMP)
map_action(TO_JUMP, ACT_SPECIAL_TRIPLE_JUMP, ACT_JUMP)
map_action(TO_JUMP, ACT_BACKFLIP, ACT_JUMP)
map_action(TO_JUMP, ACT_SIDE_FLIP, ACT_JUMP)
map_action(TO_JUMP, ACT_LONG_JUMP, ACT_JUMP)

map_action(BLOCKED, ACT_GROUND_POUND, true)
map_action(BLOCKED, ACT_DIVE, true)
map_action(BLOCKED, ACT_JUMP_KICK, true)
map_action(BLOCKED, ACT_SLIDE_KICK, true)
map_action(BLOCKED, ACT_PUNCHING, true)
map_action(BLOCKED, ACT_MOVE_PUNCHING, true)
map_action(BLOCKED, ACT_WALL_KICK_AIR, true)

-- actions whose speed the SMB1 physics take over
map_action(GROUND_ACTS, ACT_WALKING, true)
map_action(GROUND_ACTS, ACT_DECELERATING, true)
map_action(AIR_ACTS, ACT_JUMP, true)
map_action(AIR_ACTS, ACT_FREEFALL, true)

-- behaviors (names are looked up safely, a missing one is simply skipped)
local function beh_ids(names)
    local t = {}
    for _, n in ipairs(names) do
        local id = _G[n]
        if id ~= nil then t[#t + 1] = id end
    end
    return t
end

local BRICK_IDS = beh_ids({ "id_bhvBreakableBox" })                              -- cork boxes = bricks
local STOMP_IDS = beh_ids({ "id_bhvGoomba", "id_bhvKoopa", "id_bhvScuttlebug" }) -- stomp-able enemies
local PIPE_IDS  = beh_ids({ "id_bhvWarpPipe" })

-- enemies you normally have to pick up and throw. In SMB1 mode (no grab) a RUNNING hit
-- kills them instead; bosses lose 1 health instead of dying.
local THROW_IDS = beh_ids({ "id_bhvBobomb", "id_bhvChuckya", "id_bhvSmallBully", "id_bhvBigBully" })
local KING_BOB_IDS   = beh_ids({ "id_bhvKingBobomb" })
local KING_WHOMP_IDS = beh_ids({ "id_bhvWhompKingBoss" })
local WHOMP_IDS      = beh_ids({ "id_bhvSmallWhomp", "id_bhvWhompKingBoss" })
local BOSS_IDS  = beh_ids({ "id_bhvKingBobomb", "id_bhvBigBullyWithMinions" })
-- enemies that need a ground pound: landing on top of them (falling) hurts them instead
local POUND_IDS = WHOMP_IDS
local RUN_HIT_RADIUS = 50      -- extra reach added to the enemy's hitbox radius
local RUN_HIT_COOLDOWN = 30    -- frames before the same boss can be hurt again
local runHitCool = {}          -- [object] = gGlobalTimer of the last run-hit

local function has_beh(o, ids)
    if o == nil then return false end
    for i = 1, #ids do
        local r = obj_has_behavior_id(o, ids[i])
        if r == true or r == 1 then return true end
    end
    return false
end

local BRICK_LISTS = {}
for _, l in ipairs({ OBJ_LIST_SURFACE, OBJ_LIST_LEVEL, OBJ_LIST_DEFAULT, OBJ_LIST_GENACTOR }) do
    if l ~= nil then BRICK_LISTS[#BRICK_LISTS + 1] = l end
end

------------------------------------------------------------
-- HELPERS
------------------------------------------------------------
local function wrap_angle(a)
    return (a + math.pi) % (2 * math.pi) - math.pi
end

-- radians -> SM64 s16 angle
local function to_s16(rad)
    local v = math.floor(rad / (2 * math.pi) * 65536 + 0.5) % 65536
    if v >= 32768 then v = v - 65536 end
    return v
end

local function in_cutscene(m)
    return (m.action & ACT_GROUP_MASK) == ACT_GROUP_CUTSCENE
end

-- swimming, flying and cannon flight need real 3D movement: the slice just follows Mario
local function is_free_3d(m)
    if (m.action & ACT_GROUP_MASK) == ACT_GROUP_SUBMERGED then return true end
    if (m.action & ACT_FLAG_SWIMMING) ~= 0 then return true end
    if (m.action & ACT_FLAG_SWIMMING_OR_FLYING) ~= 0 then return true end
    if m.action == ACT_SHOT_FROM_CANNON then return true end
    return false
end

-- the SMB1 moveset only needs a normal (non-cutscene, non-swimming) local Mario.
-- It does NOT look at the 2D toggle.
local function smb_active(m)
    return smbMoves and m.playerIndex == 0 and not in_cutscene(m) and not is_free_3d(m)
end

-- "right" on the stick always goes toward the right of the START orientation.
-- The sign only flips once the slice is clearly past 90 degrees (with a dead band),
-- because at exactly 90 degrees the start's left/right points in and out of the screen.
local function update_ctrl_sign()
    local cs = math.cos(angle)
    if cs > 0.17 then
        ctrlSign = 1
    elseif cs < -0.17 then
        ctrlSign = -1
    end
end


-- version-independent atan2 (y = sine part, x = cosine part)
local function atan2(y, x)
    if x > 0 then
        return math.atan(y / x)
    elseif x < 0 then
        if y >= 0 then return math.atan(y / x) + math.pi end
        return math.atan(y / x) - math.pi
    end
    if y > 0 then return math.pi / 2 end
    if y < 0 then return -math.pi / 2 end
    return 0
end

-- same stick-magnitude curve the game uses (update_mario_joystick_inputs)
local function native_mag(m, mag)
    local scaled = ((mag / 64) * (mag / 64)) * 64
    if m.squishTimer ~= 0 then return scaled / 8 end
    return scaled / 2
end

-- distance of a world point from MY slice plane (the plane passes through Mario)
local function plane_dist(m, x, z)
    local nx, nz = math.sin(angle), math.cos(angle)
    return math.abs((x - m.pos.x) * nx + (z - m.pos.z) * nz)
end

------------------------------------------------------------
-- WHY THE OLD CODE NEVER ROTATED
-- The game rebuilds m.intendedYaw every frame, AFTER HOOK_BEFORE_MARIO_UPDATE, as
--     intendedYaw = atan2s(-stickY, stickX) + <the camera yaw the game uses>
-- so assigning m.intendedYaw inside before_mario_update was thrown away, and the
-- stick path only follows the slice if the game's camera yaw really equals `angle`.
-- Fix, in three layers:
--  1. the stick we hand the game is built so the game's OWN formula yields the
--     wanted direction, using a measured offset for the yaw it really adds;
--  2. after the game processed the stick (HOOK_MARIO_OVERRIDE_GEOMETRY_INPUTS /
--     HOOK_ON_INTERACTIONS, when this build has them) intendedYaw is set directly;
--  3. the offset in (1) is re-measured every frame, so (1) stays correct.
------------------------------------------------------------
local function calibrate(m)
    if sentMag <= 8 or m.intendedMag <= 0 then return end
    local rel  = atan2(sentX, -sentY)                         -- stick angle we sent
    local used = (m.intendedYaw * 2 * math.pi / 65536) - rel  -- yaw the game added
    camOffset  = wrap_angle(used - angle)
end

local function apply_intent(m)
    if m.playerIndex ~= 0 or not intentOn then return end
    if not frameCalibrated then
        calibrate(m)           -- read the game's own result BEFORE overriding it
        frameCalibrated = true
    end
    m.intendedYaw = intentYaw
    if m.intendedMag > 0 then m.input = m.input | INPUT_NONZERO_ANALOG end
end

------------------------------------------------------------
-- LOCK MARIO TO THE SLICE
-- plane through Mario: direction d = (cos a, -sin a), normal n = (sin a, cos a)
------------------------------------------------------------
local function lock_to_slice(m)
    local nx, nz = math.sin(angle), math.cos(angle)

    local off = (m.pos.x - pivotX) * nx + (m.pos.z - pivotZ) * nz
    m.pos.x = m.pos.x - off * nx
    m.pos.z = m.pos.z - off * nz

    local vn = m.vel.x * nx + m.vel.z * nz
    m.vel.x = m.vel.x - vn * nx
    m.vel.z = m.vel.z - vn * nz

    local sn = m.slideVelX * nx + m.slideVelZ * nz
    m.slideVelX = m.slideVelX - sn * nx
    m.slideVelZ = m.slideVelZ - sn * nz

    if m.marioObj ~= nil then
        m.marioObj.header.gfx.pos.x = m.pos.x
        m.marioObj.header.gfx.pos.z = m.pos.z
    end
end

------------------------------------------------------------
-- SMB1 SPEED SHAPING (runs right before the game moves Mario)
-- Ground: classic acceleration, B = run, releasing B/stick slows down.
-- Air: classic momentum + air control (steer, speed up, brake, reverse).
-- The speed is built from the previous frame's speed, so the game's own
-- walking/air acceleration this frame is replaced, not added on top.
------------------------------------------------------------
local function smb_shape_speed(m)
    local c = m.controller
    local moving = (m.input & INPUT_NONZERO_ANALOG) ~= 0 and m.intendedMag > 0

    if GROUND_ACTS[m.action] then
        local run = (c.buttonDown & B_BUTTON) ~= 0
        local target = run and SMB.RUN_MAX or SMB.WALK_MAX
        local acc = run and SMB.RUN_ACC or SMB.WALK_ACC
        local v = lastV
        if moving then
            if v < target then
                v = math.min(target, v + acc)
            else
                v = math.max(target, v - SMB.RELEASE_DEC)
            end
        else
            v = math.max(0, v - SMB.RELEASE_DEC)
        end
        mario_set_forward_vel(m, v)

    elseif AIR_ACTS[m.action] then
        local v = lastV
        if moving then
            local d = (m.intendedYaw - m.faceAngle.y) % 65536
            local cs = math.cos(d * 2 * math.pi / 65536)
            if cs >= 0 then
                if v < airMax then v = math.min(airMax, v + SMB.AIR_ACC * cs) end
            else
                v = v + SMB.AIR_ACC * cs
                if v < 0 then
                    -- speed ran out against the stick: turn around and start the other way
                    v = -v
                    m.faceAngle.y = (((m.faceAngle.y + 0x8000) + 32768) % 65536) - 32768
                end
            end
        end
        -- no input: SMB1 keeps its air momentum (no drag)
        mario_set_forward_vel(m, v)
    end
end

local function before_phys_step(m, stepType, stepArg)
    if m.playerIndex ~= 0 or not smb_active(m) then return end
    smb_shape_speed(m)
    -- returns nothing on purpose (returning a number would replace the step result)
end

------------------------------------------------------------
-- BRICKS (SMB1 moveset, normal-sized Mario only)
-- Eligible: cork boxes (BRICK_IDS). Nothing else is touched.
-- The break uses the game's own "was attacked" path, so the box explodes, plays its
-- sound and drops what it normally drops.
------------------------------------------------------------
local function pop_brick(o)
    if INT_STATUS_INTERACTED ~= nil and INT_STATUS_WAS_ATTACKED ~= nil then
        o.oInteractStatus = INT_STATUS_INTERACTED | INT_STATUS_WAS_ATTACKED
    else
        obj_mark_for_deletion(o)
    end
end

-- finds the brick closest to a point (used for the other players' copies too)
local function brick_near(x, y, z, maxDist)
    local best, bestD = nil, maxDist * maxDist
    for i = 1, #BRICK_LISTS do
        local o = obj_get_first(BRICK_LISTS[i])
        while o ~= nil do
            if has_beh(o, BRICK_IDS) then
                local dx, dy, dz = o.oPosX - x, o.oPosY - y, o.oPosZ - z
                local d = dx * dx + dy * dy + dz * dz
                if d < bestD then best, bestD = o, d end
            end
            o = obj_get_next(o)
        end
    end
    return best
end

local function break_brick_at(x, y, z)
    local o = brick_near(x, y, z, 80)
    if o ~= nil then pop_brick(o) end
end

local function ceiling_brick(m)
    local ok, o = pcall(function()
        local s = m.ceil
        if s == nil then return nil end
        return s.object
    end)
    if ok and o ~= nil and has_beh(o, BRICK_IDS) then return o end
    return nil
end

local function check_brick_break(m)
    if brickCooldown > 0 then brickCooldown = brickCooldown - 1 end
    if brickCooldown > 0 then return end
    if (m.health >> 8) <= SMALL_WEDGES then return end       -- small Mario cannot break bricks
    if (m.action & ACT_FLAG_AIR) == 0 or lastVelY < 5 then return end -- must be jumping up

    local headY = m.pos.y + NORMAL_HITBOX
    local o = nil
    if headY >= m.ceilHeight - 30 then o = ceiling_brick(m) end

    if o == nil then
        -- fallback: a brick right above Mario's head
        for i = 1, #BRICK_LISTS do
            local b = obj_get_first(BRICK_LISTS[i])
            while b ~= nil do
                if has_beh(b, BRICK_IDS) then
                    local dx, dz = b.oPosX - m.pos.x, b.oPosZ - m.pos.z
                    if dx * dx + dz * dz < 130 * 130 and math.abs(headY - b.oPosY) < 40 then
                        o = b
                        break
                    end
                end
                b = obj_get_next(b)
            end
            if o ~= nil then break end
        end
    end

    if o ~= nil then
        local x, y, z = o.oPosX, o.oPosY, o.oPosZ
        pop_brick(o)
        brickCooldown = 6
        if network_send ~= nil then
            network_send(true, { m62dBrick = true, x = x, y = y, z = z })
        end
    end
end

local function on_packet_receive(data)
    if data ~= nil and data.m62dBrick then
        break_brick_at(data.x, data.y, data.z)
    end
end

------------------------------------------------------------
-- RUN-INTO ATTACK (SMB1 moveset): running into a throwable enemy kills it,
-- a boss takes 1 damage. Walking into them does nothing special.
------------------------------------------------------------
-- one place that applies a run-hit / stomp to an enemy (never explodes, so Mario is not hurt)
-- King Bob-omb and the Whomps play the game's OWN death action when their health runs out,
-- so the fight ends the normal way (star spawns etc.).
local KING_BOB_DEATH   = 7  -- king bob-omb: death action
local KING_BOB_HURT    = 6  -- king bob-omb: "landed / hurt" action
local WHOMP_DEATH      = 8  -- small + king whomp: death action

local function smb_enemy_hit(o)
    local last = runHitCool[o]
    if last ~= nil and gGlobalTimer - last <= RUN_HIT_COOLDOWN then return end
    runHitCool[o] = gGlobalTimer

    if has_beh(o, KING_BOB_IDS) then
        if o.oAction == KING_BOB_DEATH then return end
        o.oHealth = (o.oHealth or 1) - 1
        if o.oHealth <= 0 then
            o.oHealth = 0
            o.oSubAction = 0
            o.oAction = KING_BOB_DEATH
        else
            o.oSubAction = 0
            o.oAction = KING_BOB_HURT
        end
    elseif has_beh(o, WHOMP_IDS) then
        if o.oAction == WHOMP_DEATH then return end
        local king = has_beh(o, KING_WHOMP_IDS)
        o.oHealth = (o.oHealth or 1) - 1
        if not king or o.oHealth <= 0 then
            o.oHealth = 0
            o.oSubAction = 0
            o.oAction = WHOMP_DEATH
        end
    elseif has_beh(o, BOSS_IDS) then
        o.oHealth = (o.oHealth or 1) - 1
        if o.oHealth <= 0 then
            if spawn_mist_particles ~= nil then spawn_mist_particles() end
            obj_mark_for_deletion(o)
        end
    else
        if spawn_mist_particles ~= nil then spawn_mist_particles() end
        obj_mark_for_deletion(o)
    end
end

local function in_my_slice(m, o)
    return (not enabled) or plane_dist(m, o.oPosX, o.oPosZ) <= thickness
end

-- the object Mario is about to stand on / is standing on (nil if none)
local function floor_object(m)
    local ok, o = pcall(function()
        local f = m.floor
        if f == nil then return nil end
        return f.object
    end)
    if ok then return o end
    return nil
end

-- running into a throwable enemy, and landing on top of a ground-pound enemy
local function check_enemy_attacks(m)
    local airborne = (m.action & ACT_FLAG_AIR) ~= 0
    local wasAir = (lastAction & ACT_FLAG_AIR) ~= 0
    local running = (m.controller.buttonDown & B_BUTTON) ~= 0 and math.abs(m.forwardVel) > SMB.WALK_MAX + 1

    -- ground-pound enemies (Whomps): land on them, or be about to land on them while falling.
    -- Whomps live in the surface object list, so they are found through the floor under Mario.
    local landed = wasAir and not airborne and lastVelY < -5
    local aboutToLand = airborne and lastVelY < -5 and (m.pos.y - m.floorHeight) < 60
    if landed or aboutToLand then
        local fo = floor_object(m)
        if fo ~= nil and has_beh(fo, POUND_IDS) and in_my_slice(m, fo) then
            smb_enemy_hit(fo)
            m.vel.y = SMB.STOMP_V          -- bounce off like a stomp
            if not airborne then set_mario_action(m, ACT_JUMP, 0); m.vel.y = SMB.STOMP_V end
        end
    end

    if not running then return end
    for i = 1, #OBJ_LISTS do
        local o = obj_get_first(OBJ_LISTS[i])
        while o ~= nil do
            local nextO = obj_get_next(o)
            if has_beh(o, BOSS_IDS) or has_beh(o, THROW_IDS) then
                local dx, dz = o.oPosX - m.pos.x, o.oPosZ - m.pos.z
                local dy = o.oPosY - m.pos.y
                local r = (o.hitboxRadius or 50) + RUN_HIT_RADIUS
                if in_my_slice(m, o) and dx * dx + dz * dz < r * r and dy > -80 and dy < 170 then
                    smb_enemy_hit(o)
                end
            end
            o = nextO
        end
    end
end

------------------------------------------------------------
-- SMB1 POST-STEP LOGIC (jump take-off, variable-height jump gravity, bricks)
------------------------------------------------------------
local function smb_post_step(m)
    local c = m.controller
    local airborne = (m.action & ACT_FLAG_AIR) ~= 0
    local wasAir = (lastAction & ACT_FLAG_AIR) ~= 0

    if not airborne then
        -- remember the ground speed: it decides the jump tier and the air speed cap
        groundTier = (m.forwardVel < 12) and 1 or ((m.forwardVel < 26) and 2 or 3)
        airMax = ((c.buttonDown & B_BUTTON) ~= 0 or m.forwardVel > SMB.WALK_MAX + 1) and SMB.RUN_MAX or SMB.WALK_MAX
    else
        -- jump take-off: classic SMB1 jump height / speed for this speed tier
        if m.action == ACT_JUMP and not wasAir then
            m.vel.y = SMB.JUMP_V[groundTier]
            mario_set_forward_vel(m, lastV)
        elseif AIR_ACTS[m.action] and m.action == lastAction then
            -- the game applied its own gravity (4) this frame: swap it for the SMB1 one
            if math.abs(m.vel.y - (lastVelY - 4)) < 0.01 then
                local holding = (c.buttonDown & A_BUTTON) ~= 0
                local g
                if lastVelY > 0 and holding then
                    g = SMB.HOLD_G[groundTier]
                else
                    g = SMB.FALL_G[groundTier]
                end
                m.vel.y = math.max(lastVelY - g, -SMB.TERM)
            end
        end
    end

    check_brick_break(m)
    check_enemy_attacks(m)

    -- builds without HOOK_BEFORE_PHYS_STEP: shape the speed after the step instead
    -- (it then takes effect one frame later)
    if not physHooked then smb_shape_speed(m) end
end

------------------------------------------------------------
-- HEALTH-BASED SIZE (SMB1 moveset only, applied for every player)
-- The small flag is shared through gPlayerSyncTable so every client scales the
-- right Mario. Nothing about position or planes is shared.
------------------------------------------------------------
local function apply_size(m)
    local i = m.playerIndex
    local o = m.marioObj
    if o == nil then return end

    local small = false
    if i == 0 then
        small = smbMoves and (m.health >> 8) <= SMALL_WEDGES
        if gPlayerSyncTable ~= nil and gPlayerSyncTable[0] ~= nil
            and gPlayerSyncTable[0].m62dSmall ~= small then
            gPlayerSyncTable[0].m62dSmall = small
        end
    elseif gPlayerSyncTable ~= nil and gPlayerSyncTable[i] ~= nil then
        small = gPlayerSyncTable[i].m62dSmall == true
    end

    if small then
        o.header.gfx.scale.y = SMALL_Y
        o.hitboxHeight = SMALL_HITBOX
        sized[i] = true
    elseif sized[i] then
        o.header.gfx.scale.y = 1
        o.hitboxHeight = NORMAL_HITBOX
        sized[i] = false
    end
end

------------------------------------------------------------
-- PAPER MARIO LOOK (cosmetic, own setting, works with 2D on OR off)
-- Flattens every player's model along MY view direction (the slice normal with 2D on,
-- the normal game camera's direction with 2D off).
-- Facing along the slice: the model's side axis points into the screen, so X is squashed.
-- Facing the camera: Z is squashed. In between the two blend. Hitboxes and collision
-- are not changed.
------------------------------------------------------------
local paperSized = {}

local function apply_paper(m)
    local i = m.playerIndex
    local o = m.marioObj
    if o == nil then return end
    local sc = o.header.gfx.scale

    if paperLook then
        local yaw = o.header.gfx.angle.y * 2 * math.pi / 65536
        -- with 2D on the view direction is the slice angle; with 2D off it is the
        -- normal game camera's yaw (angle from Mario to the camera)
        local view = angle
        if not enabled then view = gLakituState.yaw * 2 * math.pi / 65536 end
        local cs = math.cos(yaw - view)
        local front = cs * cs -- 1 = facing the camera, 0 = side-on
        sc.x = 1 - (1 - PAPER_THIN) * (1 - front)
        sc.z = 1 - (1 - PAPER_THIN) * front
        paperSized[i] = true
    elseif paperSized[i] then
        sc.x = 1
        sc.z = 1
        paperSized[i] = false
    end
end

------------------------------------------------------------
-- MARIO 62D POWER-UPS
-- Networked pickup objects; player effects are stored in the player sync table.
-- Controls: tap D-Pad Left to cycle; tap Triangle (Y_BUTTON) to spawn.
-- Selector setting defaults OFF.
------------------------------------------------------------
local POWERUP_STAR = 1
local POWERUP_MUSHROOM = 2
local POWERUP_NAMES = { "Starman", "Mushroom" }
local POWERUP_MODELS = {
    [POWERUP_STAR] = E_MODEL_STAR,
    [POWERUP_MUSHROOM] = E_MODEL_1UP,
}
local POWERUP_MAX_HP = 0x880
local STARMAN_FRAMES = 300 -- 10 seconds at 30 fps

local function local_global_index()
    if network_global_index_from_local ~= nil then
        return network_global_index_from_local(0)
    end
    return 0
end

local function send_m62d_packet(packet)
    if network_send ~= nil then network_send(true, packet) end
end

-- Forward declaration: the pickup behavior runs before the effect functions below.
local apply_powerup_collection

local function powerup_object_init(o)
    o.oFlags = OBJ_FLAG_UPDATE_GFX_POS_AND_ANGLE
    o.oM62DLife = 0
    if network_init_object ~= nil then network_init_object(o, true, nil) end
end

local function powerup_object_loop(o)
    if o.oM62DLife == 0 then o.oM62DLife = 1 end
    -- Gentle bounce and spin, without touching level geometry.
    -- Keep pickup radius smaller than the spawn offset so it cannot collect on its first frame.
    o.oPosY = o.oHomeY + math.abs(math.sin(o.oTimer * 0.12)) * 38
    o.oFaceAngleYaw = (o.oFaceAngleYaw + 0x300) % 65536
    local m = gMarioStates[0]
    if m == nil or m.marioObj == nil then return end
    local dx, dy, dz = m.pos.x - o.oPosX, (m.pos.y + 80) - o.oPosY, m.pos.z - o.oPosZ
    if dx * dx + dy * dy + dz * dz < 85 * 85 then
        local kind = o.oM62DType
        -- Apply locally immediately. network_send() is not guaranteed to loop a
        -- packet back to its sender, so relying on the packet handler made pickups
        -- disappear without activating their effect.
        if apply_powerup_collection ~= nil then apply_powerup_collection(kind) end
        send_m62d_packet({ m62dPowerupCollect = true, kind = kind, player = local_global_index(),
            x = o.oHomeX, y = o.oHomeY, z = o.oHomeZ })
        obj_mark_for_deletion(o)
    end
    if o.oTimer > 1800 then obj_mark_for_deletion(o) end
end

local ENEMY_IDS = beh_ids({
    "id_bhvGoomba", "id_bhvKoopa", "id_bhvBobomb", "id_bhvScuttlebug",
    "id_bhvPiranhaPlant", "id_bhvFlyGuy", "id_bhvChuckya", "id_bhvSpiny",
    "id_bhvPokey", "id_bhvSwoop", "id_bhvMoneybag",
})

local function send_player_kill(globalIndex, source)
    send_m62d_packet({ m62dPowerupKill = true, player = globalIndex, source = source or 0 })
end

id_bhvM62DPowerup = hook_behavior(nil, OBJ_LIST_GENACTOR, true, powerup_object_init, powerup_object_loop, "bhvM62DPowerup")

local function spawn_selected_powerup(m)
    local kind = selectedPowerup
    local model = POWERUP_MODELS[kind]
    if model == nil or spawn_sync_object == nil then return end
    local yaw = m.faceAngle.y * (2 * math.pi / 65536)
    -- Spawn beyond the pickup radius so the item remains in the world until approached.
    local x = m.pos.x + math.sin(yaw) * 200
    local y = m.pos.y + 95
    local z = m.pos.z + math.cos(yaw) * 200
    spawn_sync_object(id_bhvM62DPowerup, model, x, y, z, function(o)
        o.oM62DType = kind
        o.oM62DOwner = local_global_index()
        o.oHomeX, o.oHomeY, o.oHomeZ = x, y, z
        if network_send_object ~= nil then network_send_object(o, true) end
    end)
end

apply_powerup_collection = function(kind)
    local m = gMarioStates[0]
    if m == nil then return end
    if kind == POWERUP_MUSHROOM then
        m.health = POWERUP_MAX_HP
    elseif kind == POWERUP_STAR then
        starActive = true
        starmanTimer = STARMAN_FRAMES
    end
    activePowerup = starActive and POWERUP_STAR or 0
    lastPowerHealth = m.health
    if gPlayerSyncTable ~= nil and gPlayerSyncTable[0] ~= nil then
        gPlayerSyncTable[0].m62dPower = activePowerup
        gPlayerSyncTable[0].m62dStarTimer = starmanTimer
    end
    powerupHudTimer = 90
end

local on_powerup_death -- forward declaration used by the network kill handler

local function powerup_packet_receive(data)
    if data == nil then return end
    if data.m62dPowerupCollect then
        -- Remove the same pickup on every client; only the collector receives the effect.
        for li = 1, #OBJ_LISTS do
            local o = obj_get_first(OBJ_LISTS[li])
            while o ~= nil do
                local nextObj = obj_get_next(o)
                if obj_has_behavior_id(o, id_bhvM62DPowerup) then
                    local dx, dy, dz = o.oHomeX - (data.x or 0), o.oHomeY - (data.y or 0), o.oHomeZ - (data.z or 0)
                    if dx * dx + dy * dy + dz * dz < 20 * 20 then obj_mark_for_deletion(o) end
                end
                o = nextObj
            end
        end
        -- The collecting client already applied the effect locally at pickup time.
        -- This packet is only used to remove the matching networked pickup elsewhere.
    elseif data.m62dPowerupKill then
        if network_local_index_from_global ~= nil and network_local_index_from_global(data.player) == 0 then
            local m = gMarioStates[0]
            if m ~= nil and not deathBounceStarted then
                m.health = 0
                if smbMoves then
                    on_powerup_death(m)
                else
                    set_mario_action(m, ACT_STANDING_DEATH, 0)
                end
            end
        end
    end
end

local function powerup_input(m)
    if not powerupSystem or m.playerIndex ~= 0 or in_cutscene(m) then return end
    local c = m.controller
    local swap = L_JPAD
    local spawnButton = Y_BUTTON       -- PS4 Triangle
    if swap == nil or spawnButton == nil then return end

    -- Detect a fresh press ourselves. Holding a button cannot repeat an action.
    local swapDown = (c.buttonDown & swap) ~= 0
    local spawnDown = (c.buttonDown & spawnButton) ~= 0

    if swapDown and not powerupSwapWasDown then
        selectedPowerup = (selectedPowerup % 2) + 1
        powerupHudTimer = 90
    end
    if spawnDown and not powerupSpawnWasDown then
        spawn_selected_powerup(m)
        powerupHudTimer = 90
    end

    powerupSwapWasDown = swapDown
    powerupSpawnWasDown = spawnDown
end

local STAR_PALETTE_PARTS = { PANTS, SHIRT, GLOVES, SHOES, HAIR, SKIN, CAP }

local function get_local_network_player()
    if gNetworkPlayers == nil then return nil end
    return gNetworkPlayers[0]
end

local function save_star_colors(m)
    local np = get_local_network_player()
    if np ~= nil and network_player_get_override_palette_color ~= nil then
        savedStarColors = { palette = {} }
        for i = 1, #STAR_PALETTE_PARTS do
            local part = STAR_PALETTE_PARTS[i]
            local ok, color = pcall(network_player_get_override_palette_color, np, part)
            if ok and color ~= nil then
                savedStarColors.palette[part] = { r = color.r, g = color.g, b = color.b }
            end
        end
        if next(savedStarColors.palette) ~= nil then return end
    end
    if m.marioBodyState ~= nil then
        local bs = m.marioBodyState
        savedStarColors = { shadeR = bs.shadeR, shadeG = bs.shadeG, shadeB = bs.shadeB,
            lightR = bs.lightR, lightG = bs.lightG, lightB = bs.lightB }
    end
end

local function restore_star_colors(m)
    if savedStarColors == nil then return end
    local np = get_local_network_player()
    if savedStarColors.palette ~= nil and np ~= nil and network_player_set_override_palette_color ~= nil then
        for part, color in pairs(savedStarColors.palette) do
            network_player_set_override_palette_color(np, part, color)
        end
    elseif m ~= nil and m.marioBodyState ~= nil then
        local bs = m.marioBodyState
        bs.shadeR, bs.shadeG, bs.shadeB = savedStarColors.shadeR, savedStarColors.shadeG, savedStarColors.shadeB
        bs.lightR, bs.lightG, bs.lightB = savedStarColors.lightR, savedStarColors.lightG, savedStarColors.lightB
    end
    savedStarColors = nil
end

local function set_star_rainbow(m, frame)
    local phase = (frame % 36) / 36
    local r = math.floor((math.sin(phase * math.pi * 2) * 0.5 + 0.5) * 255)
    local g = math.floor((math.sin(phase * math.pi * 2 + 2.094) * 0.5 + 0.5) * 255)
    local b = math.floor((math.sin(phase * math.pi * 2 + 4.188) * 0.5 + 0.5) * 255)
    local np = get_local_network_player()
    if np ~= nil and network_player_set_override_palette_color ~= nil then
        local color = { r = r, g = g, b = b }
        for i = 1, #STAR_PALETTE_PARTS do
            network_player_set_override_palette_color(np, STAR_PALETTE_PARTS[i], color)
        end
    elseif m.marioBodyState ~= nil then
        -- Fallback for builds without palette override support; Mario stays visible.
        m.marioBodyState.shadeR, m.marioBodyState.shadeG, m.marioBodyState.shadeB = r, g, b
        m.marioBodyState.lightR, m.marioBodyState.lightG, m.marioBodyState.lightB = r, g, b
    end
end

local function powerup_player_update(m)
    local i = m.playerIndex
    local pst = gPlayerSyncTable ~= nil and gPlayerSyncTable[i] or nil
    if i ~= 0 then return end

    if starActive then
        if savedStarColors == nil then save_star_colors(m) end
        starmanTimer = math.max(0, starmanTimer - 1)
        starColorFrame = starColorFrame + 1
        -- Cycle the actual per-player palette; Mario remains fully rendered.
        set_star_rainbow(m, starColorFrame)
        if starmanTimer <= 0 then
            starActive = false
            restore_star_colors(m)
        else
            for li = 1, #OBJ_LISTS do
                local o = obj_get_first(OBJ_LISTS[li])
                while o ~= nil do
                    local nextObj = obj_get_next(o)
                    if has_beh(o, ENEMY_IDS) then
                        local dx, dy, dz = o.oPosX - m.pos.x, o.oPosY - (m.pos.y + 60), o.oPosZ - m.pos.z
                        if dx * dx + dy * dy + dz * dz < 125 * 125 then obj_mark_for_deletion(o) end
                    end
                    o = nextObj
                end
            end
            if gMarioStates ~= nil and gNetworkPlayers ~= nil then
                for j = 1, MAX_PLAYERS - 1 do
                    if gNetworkPlayers[j] ~= nil and gNetworkPlayers[j].connected then
                        local other = gMarioStates[j]
                        if other ~= nil then
                            local dx, dy, dz = other.pos.x - m.pos.x, other.pos.y - m.pos.y, other.pos.z - m.pos.z
                            if dx * dx + dy * dy + dz * dz < 115 * 115 then
                                send_player_kill(network_global_index_from_local(j), POWERUP_STAR)
                            end
                        end
                    end
                end
            end
        end
    elseif savedStarColors ~= nil then
        restore_star_colors(m)
    end

    activePowerup = starActive and POWERUP_STAR or 0
    if pst ~= nil then
        pst.m62dPower = activePowerup
        pst.m62dStarTimer = starmanTimer
    end
    lastPowerHealth = m.health
end

on_powerup_death = function(m)
    if m.playerIndex ~= 0 or not smbMoves then return end
    if savedStarColors ~= nil then restore_star_colors(m) end
    starActive = false
    starmanTimer = 0
    if deathBounceFinishing then return end
    if deathBounceStarted then return false end
    deathBounceStarted = true
    deathBounceFinishing = false
    deathBounceFalling = false
    deathBounceTimer = 22
    deathBounceFallTimer = 0
    -- Keep one temporary health wedge while the SMB1-style bounce/fall plays.
    m.health = 0x100
    m.vel.y = 48
    set_mario_action(m, ACT_FREEFALL, 0)
    return false -- suppress normal death until the bounce and below-ground fall finish
end

local function powerup_death_update(m)
    if m.playerIndex ~= 0 or not deathBounceStarted then return end
    if deathBounceTimer > 0 then
        deathBounceTimer = deathBounceTimer - 1
        if deathBounceTimer == 0 then
            deathBounceFalling = true
            deathBounceFallTimer = 0
            m.vel.y = -38
            set_mario_action(m, ACT_FREEFALL, 0)
        end
        return
    end

    if deathBounceFalling then
        deathBounceFallTimer = deathBounceFallTimer + 1
        m.vel.y = math.max(m.vel.y - 3, -55)
        -- Move Mario's actual object below the floor during the fall phase.
        -- This is intentionally after the bounce, not during the upward launch.
        m.pos.y = m.pos.y - 42
        if m.marioObj ~= nil then
            m.marioObj.oPosY = m.pos.y
            m.marioObj.header.gfx.pos.y = m.pos.y
        end
        if deathBounceFallTimer >= 18 then
            deathBounceFalling = false
            deathBounceFinishing = true
            m.health = 0
            set_mario_action(m, ACT_STANDING_DEATH, 0)
            -- Keep the body below the ground as the death action takes over.
            m.pos.y = m.pos.y - 500
            if m.marioObj ~= nil then
                m.marioObj.oPosY = m.pos.y
                m.marioObj.header.gfx.pos.y = m.pos.y
            end
            deathBounceStarted = false
            -- Keep deathBounceFinishing true so the final death is allowed through the hook.
        end
    end
end

------------------------------------------------------------
-- MAIN MARIO HOOKS
------------------------------------------------------------
local function before_mario_update(m)
    if m.playerIndex ~= 0 then return end

    -- the plane passes through Mario at the start of every frame,
    -- so rotating the slice never moves him
    pivotX, pivotZ = m.pos.x, m.pos.z
    intentOn = false
    frameCalibrated = false

    local c = m.controller
    pipeDown = (c.stickY <= -50) -- read BEFORE the 2D code remaps the stick
    powerup_input(m)

    if in_cutscene(m) then return end
    local down = c.buttonDown
    local twoD = enabled

    ------------------------------------------------------------
    -- 2D camera / plane controls (independent of the moveset)
    ------------------------------------------------------------
    if twoD then
        -- camera: tilt (C-Up / C-Down), zoom (D-Pad Up / Down)
        local oldTilt, oldDist = tilt, camDist
        if (down & U_CBUTTONS) ~= 0 then tilt = math.max(0, tilt - tiltSpeed) end
        if (down & D_CBUTTONS) ~= 0 then tilt = math.min(MAX_TILT, tilt + tiltSpeed) end
        if (down & U_JPAD) ~= 0 then camDist = math.max(MIN_DIST, camDist - 30) end
        if (down & D_JPAD) ~= 0 then camDist = math.min(MAX_DIST, camDist + 30) end
        if tilt ~= oldTilt or camDist ~= oldDist then camSaveTimer = 45 end

        -- free, slow rotation (R / L or C-Right / C-Left)
        local prev = angle
        local rDown = (down & (R_TRIG | R_CBUTTONS)) ~= 0
        local lDown = (down & (L_TRIG | L_CBUTTONS)) ~= 0
        if rDown and lDown then
            local step = math.min(rotSpeed * 3, math.abs(angle))
            if angle > 0 then angle = angle - step else angle = angle + step end
        elseif rDown then
            angle = angle + rotSpeed
        elseif lDown then
            angle = angle - rotSpeed
        end
        angle = wrap_angle(angle)
        update_ctrl_sign()

        -- the C buttons only move the camera: hide them from the game
        -- so they can't trigger first-person view or anything else
        c.buttonDown = down & ~C_MASK
        c.buttonPressed = c.buttonPressed & ~C_MASK

        -- stick left/right = along the slice
        if m.area ~= nil and m.area.camera ~= nil then
            m.area.camera.yaw = to_s16(angle)
        end

        local delta = wrap_angle(angle - prev)
        if not is_free_3d(m) then
            -- in the air Mario can't steer back on his own, so keep his heading
            -- lined up with the slice while it rotates (no slowdown mid-jump)
            if delta ~= 0 and (m.action & ACT_FLAG_AIR) ~= 0 and m.wall == nil
                and (m.action & ACT_FLAG_ON_POLE) == 0 then
                local fa = m.faceAngle.y + to_s16(delta)
                m.faceAngle.y = ((fa + 32768) % 65536) - 32768
            end
        end
    end

    ------------------------------------------------------------
    -- SMB1 input rules (work with 2D on or off)
    ------------------------------------------------------------
    if smbMoves and not is_free_3d(m) and (m.action & ACT_FLAG_ON_POLE) == 0 then
        -- no punch / kick / dive: B only means "run"
        c.buttonPressed = c.buttonPressed & ~B_BUTTON
        -- no ground pound
        if (m.action & ACT_FLAG_AIR) ~= 0 then
            c.buttonPressed = c.buttonPressed & ~Z_TRIG
        end
    end

    ------------------------------------------------------------
    -- 2D stick remap (only when 2D is on)
    ------------------------------------------------------------
    if not twoD or is_free_3d(m) then return end

    -- 2D controls (poles still use the stick for climbing)
    if (m.action & ACT_FLAG_ON_POLE) == 0 then
        local sx = c.stickX
        if fixedControls then sx = sx * ctrlSign end

        -- horizontal stick strength only: up/down never moves Mario in/out of the screen
        local mag = 0
        if smbMoves then
            -- digital left/right like the NES: walk, hold B to run
            if math.abs(sx) > 10 then
                if (c.buttonDown & B_BUTTON) ~= 0 then mag = 64 else mag = 44 end
            end
        else
            mag = math.min(math.abs(sx), 64)
        end

        c.rawStickY = 0
        if mag > 0 then
            -- Direction along the CURRENT slice. The camera sits on the slice normal at
            -- yaw `angle`, so the on-screen right vector is yaw (angle + 90 deg) and
            -- the on-screen left vector is yaw (angle - 90 deg). At angle 0 this is
            -- exactly the original left/right; every rotation turns it with the slice.
            local dir    = (sx < 0) and -1 or 1
            local wanted = angle + dir * (math.pi / 2)

            -- Stick that makes the game's own formula
            --     atan2s(-stickY, stickX) + gameCamYaw
            -- come out at `wanted`, whatever camera yaw the game really adds.
            local rel = wrap_angle(dir * (math.pi / 2) - camOffset)
            sentX, sentY, sentMag = mag * math.sin(rel), -mag * math.cos(rel), mag
            c.stickX   = sentX
            c.stickY   = sentY
            c.stickMag = mag

            intentOn  = true
            intentYaw = to_s16(wanted)

            -- if this build runs the hook after the game's input pass, this is enough;
            -- otherwise apply_intent() enforces it after the game's pass
            m.intendedYaw = intentYaw
            m.intendedMag = native_mag(m, mag)
            m.input = m.input | INPUT_NONZERO_ANALOG
        else
            -- stick released: no directional input at all
            sentX, sentY, sentMag = 0, 0, 0
            c.stickX   = 0
            c.stickY   = 0
            c.stickMag = 0
            m.intendedMag = 0
            m.input = m.input & ~INPUT_NONZERO_ANALOG
        end
    end
end

local function mario_update(m)
    apply_size(m) -- every player (the small flag comes through the sync table)
    apply_paper(m) -- every player, flattened relative to MY slice
    powerup_player_update(m)
    powerup_death_update(m)

    if m.playerIndex ~= 0 then return end

    -- builds without the after-input hooks: measure the game's camera yaw at the end of the frame
    if enabled and not overrideHooked and intentOn and not frameCalibrated then
        calibrate(m)
        frameCalibrated = true
    end

    if not in_cutscene(m) and not is_free_3d(m) then
        if smbMoves then smb_post_step(m) end
        if enabled then lock_to_slice(m) end
    end

    lastV, lastVelY, lastAction = m.forwardVel, m.vel.y, m.action
end

-- run after the game has turned the stick into m.intendedYaw (hooks only exist in newer builds)
local function on_geometry_inputs(m)
    apply_intent(m)
    -- returns nothing on purpose: returning false would skip Mario's geometry logic
end

local function on_interactions(m)
    apply_intent(m)
end

-- turns SM64's special moves into a plain SMB1-style jump (or blocks them)
-- (depends only on the moveset setting, NOT on the 2D toggle)
local function before_set_action(m, incomingAction)
    if m.playerIndex ~= 0 or not smbMoves then return end
    if in_cutscene(m) or is_free_3d(m) then return end
    if BLOCKED[incomingAction] then return 1 end
    local replacement = TO_JUMP[incomingAction]
    if replacement ~= nil then return replacement end
end

------------------------------------------------------------
-- INTERACTIONS: pipes, stomps, and slice-isolated player contact
------------------------------------------------------------
local function allow_interact(m, o, interactType)
    if m.playerIndex ~= 0 or o == nil then return end

    -- other players outside MY slice can't touch me
    if enabled and INTERACT_PLAYER ~= nil and interactType == INTERACT_PLAYER
        and not in_cutscene(m) and not is_free_3d(m) then
        if plane_dist(m, o.oPosX, o.oPosZ) > thickness then return false end
    end

    -- SMB1 mode has no grab: running into a throwable enemy kills it (touch path)
    if smb_active(m) and INTERACT_GRABBABLE ~= nil and interactType == INTERACT_GRABBABLE
        and (m.controller.buttonDown & B_BUTTON) ~= 0
        and math.abs(m.forwardVel) > SMB.WALK_MAX + 1 then
        local isBoss = has_beh(o, BOSS_IDS)
        if isBoss or has_beh(o, THROW_IDS) then
            smb_enemy_hit(o)
            return false
        end
    end

    -- SMB1 pipes: Mario has to be on the ground AND press DOWN; the warp itself is untouched
    if smbMoves and INTERACT_WARP ~= nil and interactType == INTERACT_WARP and has_beh(o, PIPE_IDS) then
        if not pipeDown or (m.action & ACT_FLAG_AIR) ~= 0 then return false end
    end
end

local function allow_pvp_attack(attacker, victim, interaction)
    if not enabled or victim.playerIndex ~= 0 then return end
    if plane_dist(victim, attacker.pos.x, attacker.pos.z) > thickness then return false end
end

local function on_interact(m, o, interactType, didInteract)
    if m.playerIndex ~= 0 or not didInteract or not smb_active(m) then return end
    if INTERACT_BOUNCE_TOP == nil or interactType ~= INTERACT_BOUNCE_TOP then return end
    if not has_beh(o, STOMP_IDS) then return end -- bosses / special enemies keep vanilla behavior
    -- only a real stomp: Mario is still in a plain air action and was bounced up by the game
    if m.action ~= ACT_JUMP and m.action ~= ACT_FREEFALL then return end
    if m.vel.y < 25 then return end
    if (m.controller.buttonDown & A_BUTTON) ~= 0 then
        m.vel.y = SMB.STOMP_HOLD
    else
        m.vel.y = SMB.STOMP_V
    end
end

------------------------------------------------------------
-- CAMERA: tilted down so the ground is visible, looking at the slice.
-- near/far clip planes cut away everything except the slice.
-- This is also the player-visibility clipping: the clip planes belong to THIS
-- player's own camera and clip every model, other players included, so you only see
-- the part of another player that overlaps your slice. No one's position is touched.
------------------------------------------------------------
local function update_camera(m)
    local nx, nz = math.sin(angle), math.cos(angle)
    local ct, st = math.cos(tilt), math.sin(tilt)

    local fy = m.pos.y + 120
    if camFocusY == nil or math.abs(camFocusY - fy) > 800 then
        camFocusY = fy
    else
        camFocusY = camFocusY + (fy - camFocusY) * 0.2
    end

    local fx, fz = m.pos.x, m.pos.z
    local px = fx + nx * camDist * ct
    local py = camFocusY + camDist * st
    local pz = fz + nz * camDist * ct

    camera_freeze()
    vec3f_set(gLakituState.focus, fx, camFocusY, fz)
    vec3f_set(gLakituState.curFocus, fx, camFocusY, fz)
    vec3f_set(gLakituState.goalFocus, fx, camFocusY, fz)
    vec3f_set(gLakituState.pos, px, py, pz)
    vec3f_set(gLakituState.curPos, px, py, pz)
    vec3f_set(gLakituState.goalPos, px, py, pz)
    gLakituState.yaw = to_s16(angle)
    gLakituState.nextYaw = to_s16(angle)

    -- the game turns the stick into a walking direction using the camera's yaw,
    -- so keep that yaw equal to the visible slice angle at all times
    if m.area ~= nil and m.area.camera ~= nil then
        m.area.camera.yaw = to_s16(angle)
    end

    -- when the camera looks down, the clip planes are tilted relative to the slice,
    -- so widen them enough that the whole height of the screen stays inside the slice
    local half = math.tan(math.rad(FOV) / 2) * camDist * 0.9
    local depth = thickness * ct + half * st

    set_override_fov(FOV)
    set_override_near(math.max(camDist - depth, 50))
    set_override_far(camDist + depth)
end

local function release_camera()
    camera_unfreeze()
    set_override_fov(0)
    set_override_near(0)
    set_override_far(0)
    camFocusY = nil
end


------------------------------------------------------------
-- ROTATION INDICATOR (small, movable, can be switched off)
------------------------------------------------------------
local function hud_text_width(text, scale)
    if djui_hud_measure_text ~= nil then
        return djui_hud_measure_text(text) * scale
    end
    return #text * 14 * scale
end

local function draw_hud_line(text, scale, pctX, pctY, alpha)
    local screenW = djui_hud_get_screen_width()
    local screenH = djui_hud_get_screen_height()
    local pad = 4
    local w = hud_text_width(text, scale) + pad * 2
    local h = 32 * scale + pad * 2
    -- percentages place the box inside the free screen area, so it can never leave the screen
    local x = (screenW - w) * math.max(0, math.min(100, pctX)) / 100
    local y = (screenH - h) * math.max(0, math.min(100, pctY)) / 100
    djui_hud_set_color(0, 0, 0, math.floor(alpha * 0.45))
    djui_hud_render_rect(x, y, w, h)
    djui_hud_set_color(255, 255, 255, alpha)
    djui_hud_print_text(text, x + pad, y + pad, scale)
    return h
end

local function on_hud_render()
    if (not enabled or not showRotation) and not powerupSystem then return end

    djui_hud_set_resolution(RESOLUTION_DJUI)
    local h = 0
    if enabled and showRotation then
        local degrees = math.floor(angle * 180 / math.pi + 0.5) % 360
        h = draw_hud_line(string.format("ROT %03d deg", degrees), 0.5, rotationHudX, rotationHudY, 210)
    end
    if powerupSystem then
        local selectedName = POWERUP_NAMES[selectedPowerup] or "Starman"
        local activeNames = {}
        if starActive then activeNames[#activeNames + 1] = "Starman " .. tostring(starmanTimer) end
        if #activeNames == 0 then activeNames[1] = "None" end
        draw_hud_line("SELECT: " .. selectedName .. "  ACTIVE: " .. table.concat(activeNames, " + "),
            0.58, 2, 90, 235)
    end

    if debugMove then
        local m = gMarioStates[0]
        local want = math.floor(intentYaw * 360 / 65536 + 0.5) % 360
        local got  = math.floor(m.intendedYaw * 360 / 65536 + 0.5) % 360
        local off  = math.floor(camOffset * 180 / math.pi + 0.5)
        local line = string.format("want %03d  got %03d  off %d  %s", want, got, off,
            intentOn and "steer" or "idle")
        local screenH = djui_hud_get_screen_height()
        local yPct = rotationHudY + (h + 2) * 100 / math.max(1, screenH - h)
        draw_hud_line(line, 0.4, rotationHudX, math.min(100, yPct), 170)
    end
end

------------------------------------------------------------
-- OBJECTS OUTSIDE THE SLICE CAN'T TOUCH YOU
------------------------------------------------------------
local function slice_objects(m, active)
    if not active and not hadMarks then return end

    local nx, nz = math.sin(angle), math.cos(angle)
    local px, pz = m.pos.x, m.pos.z

    for i = 1, #OBJ_LISTS do
        local o = obj_get_first(OBJ_LISTS[i])
        while o ~= nil do
            if active then
                local dist = math.abs((o.oPosX - px) * nx + (o.oPosZ - pz) * nz)
                if dist > thickness then
                    if o.oSliceOff == 1 then
                        o.oIntangibleTimer = -1
                    elseif o.oIntangibleTimer ~= -1 then
                        o.oSliceOff = 1
                        o.oIntangibleTimer = -1
                    end
                elseif o.oSliceOff == 1 then
                    o.oSliceOff = 0
                    o.oIntangibleTimer = 0
                end
            elseif o.oSliceOff == 1 then
                o.oSliceOff = 0
                o.oIntangibleTimer = 0
            end
            o = obj_get_next(o)
        end
    end

    hadMarks = active
end

------------------------------------------------------------
-- UPDATE / LEVEL / MENU / COMMAND
------------------------------------------------------------
local function on_update()
    local m = gMarioStates[0]
    if camSaveTimer > 0 then
        camSaveTimer = camSaveTimer - 1
        if camSaveTimer == 0 then save_camera() end
    end
    if powerupHudTimer > 0 then powerupHudTimer = powerupHudTimer - 1 end
    local active = enabled and not in_cutscene(m)

    if active then
        update_camera(m)
        camHeld = true
    elseif camHeld then
        release_camera()
        camHeld = false
    end

    slice_objects(m, active and not is_free_3d(m))
end

local function on_level_init()
    angle = 0
    ctrlSign = 1
    camFocusY = nil
    hadMarks = false
    camOffset = 0
    intentOn = false
    lastV, lastVelY, lastAction = 0, 0, 0
    groundTier = 2
    airMax = SMB.WALK_MAX
    brickCooldown = 0
    runHitCool = {}
    activePowerup, starmanTimer = 0, 0
    starActive = false
    if savedStarColors ~= nil then restore_star_colors(gMarioStates[0]) end
    deathBounceTimer, deathBounceFallTimer = 0, 0
    deathBounceFalling, deathBounceStarted, deathBounceFinishing = false, false, false
    lastPowerHealth = gMarioStates[0].health
end

hook_event(HOOK_BEFORE_MARIO_UPDATE, before_mario_update)
hook_event(HOOK_MARIO_UPDATE, mario_update)
hook_event(HOOK_UPDATE, on_update)
hook_event(HOOK_ON_LEVEL_INIT, on_level_init)
if HOOK_ON_HUD_RENDER ~= nil then
    hook_event(HOOK_ON_HUD_RENDER, on_hud_render)
end
if HOOK_BEFORE_SET_MARIO_ACTION ~= nil then
    hook_event(HOOK_BEFORE_SET_MARIO_ACTION, before_set_action)
end
-- after-input hooks: only in newer sm64coopdx builds, so check before using them
if HOOK_MARIO_OVERRIDE_GEOMETRY_INPUTS ~= nil then
    hook_event(HOOK_MARIO_OVERRIDE_GEOMETRY_INPUTS, on_geometry_inputs)
    overrideHooked = true
end
if HOOK_ON_INTERACTIONS ~= nil then
    hook_event(HOOK_ON_INTERACTIONS, on_interactions)
    overrideHooked = true
end
-- SMB1 physics / pipes / stomps / bricks / player isolation (each one only if this build has the hook)
if HOOK_BEFORE_PHYS_STEP ~= nil then
    hook_event(HOOK_BEFORE_PHYS_STEP, before_phys_step)
    physHooked = true
end
if HOOK_ALLOW_INTERACT ~= nil then
    hook_event(HOOK_ALLOW_INTERACT, allow_interact)
end
if HOOK_ON_INTERACT ~= nil then
    hook_event(HOOK_ON_INTERACT, on_interact)
end
if HOOK_ALLOW_PVP_ATTACK ~= nil then
    hook_event(HOOK_ALLOW_PVP_ATTACK, allow_pvp_attack)
end
if HOOK_ON_PACKET_RECEIVE ~= nil then
    hook_event(HOOK_ON_PACKET_RECEIVE, on_packet_receive)
    hook_event(HOOK_ON_PACKET_RECEIVE, powerup_packet_receive)
end
if HOOK_ON_DEATH ~= nil then
    hook_event(HOOK_ON_DEATH, on_powerup_death)
end

-- load the saved settings first, so the menu starts with them
enabled       = load_bool("enabled", true)
smbMoves      = load_bool("smbMoves", false)
fixedControls = load_bool("fixedControls", false)
paperLook     = load_bool("paperLook", false)
showRotation  = load_bool("showRotation", true)
rotationHudX  = math.floor(load_num("hudX", 50, 0, 100))
rotationHudY  = math.floor(load_num("hudY", 35, 0, 100))
rotSlider     = math.floor(load_num("rotSpeed", 7, 1, 30))
rotSpeed      = math.rad(rotSlider / 10)
thickness     = math.floor(load_num("thickness", 150, 40, 600))
tilt          = math.rad(math.floor(load_num("camTilt", 20, 0, 75)))
camDist       = math.floor(load_num("camDist", 2000, MIN_DIST, MAX_DIST))
debugMove     = false -- the debug readout always starts off
powerupSystem = load_bool("powerupSystem", false)

hook_mod_menu_checkbox("Mario 62D enabled", enabled, function(_, value)
    enabled = value
    save_setting("enabled", value)
end)
hook_mod_menu_checkbox("SMB1-style moves (walk, run, jump)", smbMoves, function(_, value)
    smbMoves = value
    save_setting("smbMoves", value)
end)
hook_mod_menu_checkbox("Power-up selector (OFF by default; D-Pad Left swaps, Triangle spawns)", powerupSystem, function(_, value)
    powerupSystem = value
    save_setting("powerupSystem", value)
end)
hook_mod_menu_checkbox("Paper Mario look (flat 2D Mario)", paperLook, function(_, value)
    paperLook = value
    save_setting("paperLook", value)
end)
hook_mod_menu_checkbox("Keep left/right tied to start direction", fixedControls, function(_, value)
    fixedControls = value
    save_setting("fixedControls", value)
end)
hook_mod_menu_checkbox("Show rotation indicator", showRotation, function(_, value)
    showRotation = value
    save_setting("showRotation", value)
end)
hook_mod_menu_slider("Rotation indicator X position (%)", rotationHudX, 0, 100, function(_, value)
    rotationHudX = value
    save_setting("hudX", value)
end)
hook_mod_menu_slider("Rotation indicator Y position (%)", rotationHudY, 0, 100, function(_, value)
    rotationHudY = value
    save_setting("hudY", value)
end)
hook_mod_menu_checkbox("Movement debug readout", false, function(_, value)
    debugMove = value -- not saved on purpose: it always starts off
end)
hook_mod_menu_slider("Rotation speed", rotSlider, 1, 30, function(_, value)
    rotSpeed = math.rad(value / 10)
    save_setting("rotSpeed", value)
end)
hook_mod_menu_slider("Camera tilt", math.floor(math.deg(tilt) + 0.5), 0, 75, function(_, value)
    tilt = math.rad(value)
    save_setting("camTilt", value)
end)
hook_mod_menu_slider("Slice thickness", thickness, 40, 600, function(_, value)
    thickness = value
    save_setting("thickness", value)
end)
hook_mod_menu_slider("Zoom distance", camDist, MIN_DIST, MAX_DIST, function(_, value)
    camDist = value
    save_setting("camDist", value)
end)

hook_chat_command("mario62d", "[on|off] turn Mario 62D on or off", function(msg)
    msg = (msg or ""):lower()
    if msg == "on" then
        enabled = true
    elseif msg == "off" then
        enabled = false
    else
        enabled = not enabled
    end
    save_setting("enabled", enabled)
    djui_chat_message_create("Mario 62D: " .. (enabled and "on" or "off"))
    return true
end)

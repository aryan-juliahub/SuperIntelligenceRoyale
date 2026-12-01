module Sim

using JSON3, Random
using ..Data

export World, load_world, reset!, tick!

const DT = 25.0                 # ms per tick (40 Hz)
const CELL = 32.0               # spatial grid cell, world units
const MAX_BULLETS = 8192
const MAX_LOOT = 4096
const EVENT_CAP = 4096          # power of two
const GUN_LOOT_R = 3.4
const AMMO_LOOT_R = 2.0
const PICKUP_SLACK = 0.75
const FIST_SWITCH = 250.0

const SLOT_FISTS = Int8(3)

include("geometry.jl")

# ------------------------------------------------------------------ events

const EV_SHOT = 0x01         # a=player b=gun
const EV_PUNCH = 0x02        # a=player
const EV_HIT_PLAYER = 0x03   # a=victim b=attacker
const EV_HIT_OBS = 0x04      # a=obstacle owner b=obstacle info
const EV_DESTROY_OBS = 0x05  # a=obstacle owner b=obstacle info
const EV_RELOAD = 0x06       # a=player b=gun
const EV_RELOADED = 0x07     # a=player b=gun
const EV_PICKUP = 0x08       # a=player b=loot kind c=item
const EV_KILL = 0x09         # a=victim b=killer (0 = gas) c=gun (0 = fists/gas)
const EV_SWITCH = 0x0a       # a=player b=gun (0 = fists)
const EV_EMPTY = 0x0b        # a=player b=gun
const EV_WIN = 0x0c          # a=winner (0 = nobody)

"""Fixed-size ring of game events. Readers keep their own cursor and read `(cursor, head]`."""
struct Events
    kind::Vector{UInt8}
    x::Vector{Float32}; y::Vector{Float32}
    a::Vector{Int32}; b::Vector{Int32}; c::Vector{Int32}
    head::Base.RefValue{Int}
end
Events() = Events(zeros(UInt8, EVENT_CAP), zeros(Float32, EVENT_CAP), zeros(Float32, EVENT_CAP),
                  zeros(Int32, EVENT_CAP), zeros(Int32, EVENT_CAP), zeros(Int32, EVENT_CAP), Ref(0))

@inline function emit!(ev::Events, kind, x, y, a, b = 0, c = 0)
    h = ev.head[] += 1
    k = (h - 1) & (EVENT_CAP - 1) + 1
    @inbounds begin
        ev.kind[k] = kind; ev.x[k] = x; ev.y[k] = y; ev.a[k] = a; ev.b[k] = b; ev.c[k] = c
    end
    nothing
end
@inline evslot(h) = (h - 1) & (EVENT_CAP - 1) + 1

# ------------------------------------------------------------------ dynamic state

struct Players
    x::Vector{Float64}; y::Vector{Float64}
    rot::Vector{Float64}
    health::Vector{Float64}
    alive::Vector{Bool}
    moving::Vector{Bool}
    isBot::Vector{Bool}
    gun::Matrix{Int32}           # (slot 1:2, player); 0 = empty
    mag::Matrix{Int32}
    active::Vector{Int8}         # 1, 2 or SLOT_FISTS
    ammo::Matrix{Int32}          # (ammo type, player)
    nextFire::Vector{Float64}
    reloadEnd::Vector{Float64}   # 0 = not reloading
    switchEnd::Vector{Float64}
    recoilEnd::Vector{Float64}; recoilMult::Vector{Float64}
    burst::Vector{Int32}
    prevAttack::Vector{Bool}
    lastShot::Vector{Float64}
    punchAt::Vector{Float64}; punchLeft::Vector{Bool}
    lastHurt::Vector{Float64}
    kills::Vector{Int32}
    damageDealt::Vector{Float64}
    deathTick::Vector{Int32}
    killer::Vector{Int32}
    place::Vector{Int32}
    # intents, written by input or AI before each tick
    inMX::Vector{Float64}; inMY::Vector{Float64}
    inAim::Vector{Float64}
    inAttack::Vector{Bool}
    inReload::Vector{Bool}
    inSlot::Vector{Int8}         # 0 = keep
    inInteract::Vector{Bool}
end

function Players(n, nammo)
    f() = zeros(Float64, n); i() = zeros(Int32, n); b() = fill(false, n)
    Players(f(), f(), f(), fill(100.0, n), fill(true, n), b(), b(),
            zeros(Int32, 2, n), zeros(Int32, 2, n), fill(SLOT_FISTS, n), zeros(Int32, nammo, n),
            f(), f(), f(), f(), fill(1.0, n), i(), b(), fill(-1e9, n), fill(-1e9, n), b(), fill(-1e9, n),
            i(), f(), i(), i(), i(),
            f(), f(), f(), b(), b(), zeros(Int8, n), b())
end

struct Bullets
    x::Vector{Float64}; y::Vector{Float64}
    dx::Vector{Float64}; dy::Vector{Float64}
    ox::Vector{Float64}; oy::Vector{Float64}
    speed::Vector{Float64}; maxd::Vector{Float64}
    damage::Vector{Float64}; obsMult::Vector{Float64}
    shooter::Vector{Int32}
    gun::Vector{Int32}
end
Bullets(n) = Bullets((zeros(Float64, n) for _ in 1:10)..., zeros(Int32, n), zeros(Int32, n))

"""Ground loot: slots `1:hw` with `alive` flags; freed slots are reused from `free`."""
struct LootPool
    x::Vector{Float64}; y::Vector{Float64}
    kind::Vector{UInt8}
    item::Vector{Int32}
    count::Vector{Int32}
    alive::Vector{Bool}
    free::Vector{Int32}
end
LootPool(n) = LootPool(zeros(n), zeros(n), zeros(UInt8, n), zeros(Int32, n), zeros(Int32, n), fill(false, n), zeros(Int32, n))

mutable struct Gas
    stage::Int
    state::Int                   # 0 inactive, 1 waiting, 2 advancing
    countdownStart::Float64
    duration::Float64            # s
    ratio::Float64
    oldR::Float64; newR::Float64; curR::Float64
    oldX::Float64; oldY::Float64; newX::Float64; newY::Float64; curX::Float64; curY::Float64
    dps::Float64
    lastDamage::Float64
    nextAdvance::Float64
end

mutable struct World
    data::GameData
    map::JSON3.Object
    width::Float64; height::Float64
    shapes::Vector{Shape}
    px::Vector{Float64}; py::Vector{Float64}
    grid::StaticGrid
    stamp::Vector{UInt32}; qid::UInt32
    cand::Vector{Int32}
    # obstacles: destructible owners of shapes (buildings own their walls too)
    obsAlive::Vector{Bool}
    obsHealth::Vector{Float64}
    obsMaxHealth::Vector{Float64}
    obsX::Vector{Float64}; obsY::Vector{Float64}
    obsInfo::Vector{Int32}       # Data.obstacleInfos index, 0 for buildings
    obsRadius::Vector{Float64}   # rough size, for bots walking up to it
    objOwner::Vector{Int32}      # map object index -> owner (0 when it has no hitbox)
    lootObs::Vector{Int32}       # owners that drop loot
    lootSpawners::Vector{NTuple{3,Float64}}   # (x, y, table) from buildings
    loot::LootPool
    lootHw::Int; nfree::Int
    pl::Players
    n::Int
    pcStart::Vector{Int32}; pcItems::Vector{Int32}; pcCount::Vector{Int32}
    bl::Bullets
    nb::Int
    gas::Gas
    events::Events
    mapSize::Float64
    rng::Xoshiro
    now::Float64
    tick::Int
    alive::Int
    winner::Int
    over::Bool
    shots::Int
    hits::Int
end

# ------------------------------------------------------------------ loading

getb(d, k) = get(d, k, false) === true

function load_world(data::GameData, mapjson::String; nplayers = 80, seed = 1)
    m = JSON3.read(read(mapjson))
    shapes = Shape[]; PX = Float64[]; PY = Float64[]
    obsAlive = Bool[]; obsHealth = Float64[]; obsX = Float64[]; obsY = Float64[]; obsInfo = Int32[]; obsRadius = Float64[]
    lootObs = Int32[]; spawners = NTuple{3,Float64}[]
    objOwner = zeros(Int32, length(m.objects))
    for (oi, o) in enumerate(m.objects)
        o.layer == 0 || continue
        x = Float64(o.x); y = Float64(o.y)
        if o.kind == "obstacle"
            d = data.obstacles[o.idString]
            getb(d, :isStair) && continue
            isdoor = getb(d, :isDoor)
            flags = 0x00
            (getb(d, :noCollisions) || isdoor) || (flags |= F_MOVE)
            (getb(d, :noBulletCollision) || isdoor || getb(d, :isWindow)) || (flags |= F_BULLET)
            flags == 0 && continue
            orient = get(d, :rotationMode, 0) == 1 ? mod(round(Int, -Float64(o.rotation) / (π / 2)), 4) : 0
            push!(obsAlive, true); push!(obsX, x); push!(obsY, y)
            indes = getb(d, :indestructible) || getb(d, :isWall) || get(d, :wall, nothing) !== nothing
            push!(obsHealth, indes ? Inf : Float64(Data.getnum(d, :health, 100)))
            info = data.obstacleInfoIndex[String(o.idString)]
            push!(obsInfo, info)
            owner = Int32(length(obsAlive))
            n0 = length(shapes)
            add_hitbox!(shapes, PX, PY, d.hitbox, x, y, Float64(o.scale), orient, flags, owner)
            a = minimum(shape_aabb(shapes[k])[1] for k in n0+1:length(shapes)); b = minimum(shape_aabb(shapes[k])[2] for k in n0+1:length(shapes))
            c = maximum(shape_aabb(shapes[k])[3] for k in n0+1:length(shapes)); e = maximum(shape_aabb(shapes[k])[4] for k in n0+1:length(shapes))
            push!(obsRadius, max(c - a, e - b) / 2)
            objOwner[oi] = owner
            (!indes && data.obstacleInfos[info].lootTable != 0) && push!(lootObs, owner)
        else
            d = data.buildings[o.idString]
            for ls in get(d, :lootSpawners, ())
                t = get(data.tableIndex, String(ls.table), 0)
                t == 0 && continue
                lx, ly = addadj(x, y, Float64(ls.position.x), Float64(ls.position.y), Int(o.orientation))
                push!(spawners, (lx, ly, Float64(t)))
            end
            hb = get(d, :hitbox, nothing)
            hb === nothing && continue
            push!(obsAlive, true); push!(obsX, x); push!(obsY, y); push!(obsHealth, Inf); push!(obsInfo, 0); push!(obsRadius, 0.0)
            objOwner[oi] = Int32(length(obsAlive))
            add_hitbox!(shapes, PX, PY, hb, x, y, 1.0, Int(o.orientation), F_MOVE | F_BULLET, Int32(length(obsAlive)))
        end
    end
    W = Float64(m.width); H = Float64(m.height)
    grid = build_grid(shapes, W, H)
    st = data.gasStages[1]
    ms = (W + H) / 2
    gas = Gas(0, 0, 0.0, 0.0, 0.0, st.oldRadius * ms, st.newRadius * ms, st.oldRadius * ms,
              W / 2, H / 2, W / 2, H / 2, W / 2, H / 2, 0.0, 0.0, 0.0)
    ncell = grid.nx * grid.ny
    w = World(data, m, W, H, shapes, PX, PY, grid, zeros(UInt32, length(shapes)), 0, zeros(Int32, length(shapes)),
              obsAlive, obsHealth, copy(obsHealth), obsX, obsY, obsInfo, obsRadius, objOwner, lootObs, spawners,
              LootPool(MAX_LOOT), 0, 0,
              Players(nplayers, length(data.ammos)), nplayers, zeros(Int32, ncell + 1), zeros(Int32, nplayers), zeros(Int32, ncell),
              Bullets(MAX_BULLETS), 0, gas, Events(), ms, Xoshiro(seed), 0.0, 0, nplayers, 0, false, 0, 0)
    reset!(w, seed)
    w
end

"""Fresh match on the same map: obstacles restored, loot respawned, players placed at random."""
function reset!(w::World, seed)
    w.rng = Xoshiro(seed)
    fill!(w.obsAlive, true)
    copyto!(w.obsHealth, w.obsMaxHealth)
    fill!(w.loot.alive, false); w.lootHw = 0; w.nfree = 0
    pl = w.pl; n = w.n
    margin = 128 + 32 + 20.0
    R = w.data.playerRadius
    for i in 1:n
        while true
            x = margin + rand(w.rng) * (w.width - 2margin); y = margin + rand(w.rng) * (w.height - 2margin)
            if !overlaps(w, x, y, R + 1)
                pl.x[i] = x; pl.y[i] = y; break
            end
        end
        pl.health[i] = 100; pl.alive[i] = true; pl.moving[i] = false; pl.isBot[i] = i != 1
        pl.gun[1, i] = 0; pl.gun[2, i] = 0; pl.mag[1, i] = 0; pl.mag[2, i] = 0; pl.active[i] = SLOT_FISTS
        pl.ammo[:, i] .= 0
        pl.nextFire[i] = 0; pl.reloadEnd[i] = 0; pl.switchEnd[i] = 0; pl.recoilEnd[i] = 0; pl.recoilMult[i] = 1
        pl.burst[i] = 0; pl.prevAttack[i] = false; pl.lastShot[i] = -1e9; pl.punchAt[i] = -1e9; pl.lastHurt[i] = -1e9
        pl.kills[i] = 0; pl.damageDealt[i] = 0; pl.deathTick[i] = 0; pl.killer[i] = 0; pl.place[i] = 0
        pl.rot[i] = 2π * rand(w.rng)
        pl.inMX[i] = 0; pl.inMY[i] = 0; pl.inAim[i] = pl.rot[i]; pl.inAttack[i] = false
        pl.inReload[i] = false; pl.inSlot[i] = 0; pl.inInteract[i] = false
    end
    for (x, y, t) in w.lootSpawners
        spawn_table!(w, Int(t), x, y, 0)
    end
    gl = get(w.data.tableIndex, "ground_loot", 0)
    if gl != 0
        for _ in 1:w.data.groundLoot
            for _ in 1:50
                x = margin + rand(w.rng) * (w.width - 2margin); y = margin + rand(w.rng) * (w.height - 2margin)
                overlaps(w, x, y, 3.0) && continue
                spawn_table!(w, gl, x, y, 0); break
            end
        end
    end
    w.nb = 0; w.now = 0; w.tick = 0; w.alive = n; w.winner = 0; w.over = false; w.shots = 0; w.hits = 0
    gs = w.gas; st = w.data.gasStages[1]
    gs.stage = 0; gs.state = 0; gs.oldR = gs.newR = gs.curR = st.oldRadius * w.mapSize
    gs.oldX = gs.newX = gs.curX = w.width / 2; gs.oldY = gs.newY = gs.curY = w.height / 2
    gs.dps = 0; gs.lastDamage = 0; gs.nextAdvance = 0; gs.ratio = 0; gs.duration = 0; gs.countdownStart = 0
    w.events.head[] = 0
    w
end

include("loot.jl")
include("combat.jl")
include("gas.jl")
include("tick.jl")

end

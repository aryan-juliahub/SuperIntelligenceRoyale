module Data

using JSON3

export GameData, GunDef, AmmoDef, MeleeDef, ObstacleInfo, LootEntry, LootTable, GasStage, load_data,
       LOOT_NONE, LOOT_GUN, LOOT_AMMO, LOOT_TABLE, FIRE_SINGLE, FIRE_BURST, FIRE_AUTO

const LOOT_NONE = 0x00
const LOOT_GUN = 0x01
const LOOT_AMMO = 0x02
const LOOT_TABLE = 0x03

const FIRE_SINGLE = 0x00
const FIRE_BURST = 0x01
const FIRE_AUTO = 0x02

struct GunDef
    id::String
    name::String
    tier::Int32
    ammo::Int32                  # index into ammos
    ammoSpawn::Int32
    fireMode::UInt8
    fireDelay::Float64           # ms
    switchDelay::Float64
    shotSpread::Float64          # half-angle, radians
    moveSpread::Float64
    capacity::Int32
    reloadTime::Float64          # ms
    fullReloadTime::Float64      # ms, 0 when the gun has none
    shotsPerReload::Int32        # 0 = fill the magazine
    bulletCount::Int32
    burstShots::Int32
    burstCooldown::Float64
    jitter::Float64
    damage::Float64
    obstacleMult::Float64
    speed::Float64               # units per ms
    range::Float64
    tracerLength::Float64
    speedMult::Float64
    recoilMult::Float64
    recoilDuration::Float64
    length::Float64
    imageX::Float32              # world sprite offset, sprite px
    imageY::Float32
    fistLX::Float32; fistLY::Float32
    fistRX::Float32; fistRY::Float32
    fistsOnTop::Bool             # fists drawn above the body
    lootable::Bool
end

struct AmmoDef
    id::String
    name::String
    color::NTuple{3,UInt8}
end

struct MeleeDef
    damage::Float64
    obstacleMult::Float64
    radius::Float64
    offset::Float64
    cooldown::Float64
    speedMult::Float64
end

struct ObstacleInfo
    id::String
    material::String
    lootTable::Int32             # 0 when the obstacle drops nothing
    destroyScale::Float32
    residue::String
end

struct LootEntry
    kind::UInt8
    idx::Int32
    count::Int32
    weight::Float64
end

"""`picks` weighted picks from each group; plain tables have one group and one pick."""
struct LootTable
    name::String
    groups::Vector{Vector{LootEntry}}
    minPicks::Int32
    maxPicks::Int32
end

struct GasStage
    state::Int
    duration::Float64
    oldRadius::Float64
    newRadius::Float64
    dps::Float64
end

struct GameData
    dir::String
    guns::Vector{GunDef}
    gunIndex::Dict{String,Int}
    ammos::Vector{AmmoDef}
    ammoIndex::Dict{String,Int}
    fists::MeleeDef
    tables::Vector{LootTable}
    tableIndex::Dict{String,Int}
    obstacles::Dict{String,JSON3.Object}
    obstacleInfos::Vector{ObstacleInfo}
    obstacleInfoIndex::Dict{String,Int}
    buildings::Dict{String,JSON3.Object}
    gasStages::Vector{GasStage}
    playerRadius::Float64
    baseSpeed::Float64
    gasDamageScale::Float64
    gasUnscaledDist::Float64
    groundLoot::Int
    maxMouseDist::Float64
end

readjson(dir, f) = JSON3.read(read(joinpath(dir, f)))

num(v) = v isa Number ? Float64(v) : (v isa JSON3.Object && haskey(v, Symbol("\$number")) ? parse(Float64, String(v[Symbol("\$number")])) : error("not a number: $v"))
getnum(o, k, d) = (v = get(o, k, nothing); v === nothing ? Float64(d) : num(v))
getbool(o, k) = get(o, k, false) === true

function hsl(h, s, l)
    s /= 100; l /= 100
    c = (1 - abs(2l - 1)) * s; hp = h / 60; x = c * (1 - abs(mod(hp, 2) - 1))
    r, g, b = hp < 1 ? (c, x, 0) : hp < 2 ? (x, c, 0) : hp < 3 ? (0, c, x) : hp < 4 ? (0, x, c) : hp < 5 ? (x, 0, c) : (c, 0, x)
    m = l - c / 2
    (round(UInt8, 255(r + m)), round(UInt8, 255(g + m)), round(UInt8, 255(b + m)))
end

function load_guns(dir, ammoIndex)
    guns = GunDef[]
    for g in readjson(dir, "guns.json")
        b = g.ballistics
        bp = get(g, :burstProperties, nothing)
        fists = get(g, :fists, nothing)
        fl = fists === nothing ? nothing : get(fists, :left, nothing)
        fr = fists === nothing ? nothing : get(fists, :right, nothing)
        img = get(g, :image, nothing); ip = img === nothing ? nothing : get(img, :position, nothing)
        tracer = get(b, :tracer, nothing)
        ammo = get(ammoIndex, String(g.ammoType), 0)
        special = getbool(g, :devItem) || haskey(b, :onHitExplosion) || haskey(b, :onHitProjectile) ||
                  getbool(g, :isDual) || num(b.damage) <= 0 || ammo == 0 || getbool(g, :infiniteAmmo)
        push!(guns, GunDef(String(g.idString), String(g.name), Int32(getnum(g, :tier, 4)), Int32(ammo),
            Int32(getnum(g, :ammoSpawnAmount, 0)), UInt8(getnum(g, :fireMode, 0)),
            num(g.fireDelay), getnum(g, :switchDelay, 250),
            deg2rad(num(g.shotSpread)) / 2, deg2rad(num(g.moveSpread)) / 2,
            Int32(num(g.capacity)), 1000 * num(g.reloadTime), 1000 * getnum(g, :fullReloadTime, 0),
            Int32(getnum(g, :shotsPerReload, 0)), Int32(getnum(g, :bulletCount, 1)),
            bp === nothing ? Int32(0) : Int32(num(bp.shotsPerBurst)), bp === nothing ? 0.0 : num(bp.burstCooldown),
            getnum(g, :jitterRadius, 0),
            num(b.damage), getnum(b, :obstacleMultiplier, 1), num(b.speed), num(b.range),
            tracer === nothing ? 1.0 : getnum(tracer, :length, 1),
            getnum(g, :speedMultiplier, 1), getnum(g, :recoilMultiplier, 1), getnum(g, :recoilDuration, 0),
            getnum(g, :length, 5),
            Float32(ip === nothing ? 80 : getnum(ip, :x, 80)), Float32(ip === nothing ? 0 : getnum(ip, :y, 0)),
            Float32(fl === nothing ? 38 : getnum(fl, :x, 38)), Float32(fl === nothing ? -35 : getnum(fl, :y, -35)),
            Float32(fr === nothing ? 38 : getnum(fr, :x, 38)), Float32(fr === nothing ? 35 : getnum(fr, :y, 35)),
            fists !== nothing && max(getnum(fists, :leftZIndex, 1), getnum(fists, :rightZIndex, 1)) >= 4,
            !special))
    end
    guns
end

function entry(e, gunIndex, ammoIndex, tableNames)
    w = getnum(e, :weight, 1)
    if haskey(e, :table)
        t = String(e.table)
        return LootEntry(LOOT_TABLE, Int32(get(tableNames, t, 0)), 1, w)
    end
    v = get(e, :item, "")
    it = v isa AbstractString ? String(v) : ""      # the null-item symbol means "nothing"
    c = Int32(getnum(e, :count, 1))
    g = get(gunIndex, it, 0)
    g != 0 && return LootEntry(LOOT_GUN, Int32(g), c, w)
    a = get(ammoIndex, it, 0)
    a != 0 && return LootEntry(LOOT_AMMO, Int32(a), c, w)
    LootEntry(LOOT_NONE, 0, 0, w)
end

"""Loot tables, with items other than lootable guns and ammo resolved to `LOOT_NONE`."""
function load_tables(dir, guns, gunIndex, ammoIndex)
    raw = readjson(dir, "lootTables_normal.json")
    names = String[String(k) for k in keys(raw)]
    tableNames = Dict(n => i for (i, n) in enumerate(names))
    lootableGun = Dict(k => v for (k, v) in gunIndex if guns[v].lootable)
    tables = LootTable[]
    for n in names
        t = raw[Symbol(n)]
        mk(list) = LootEntry[entry(e, lootableGun, ammoIndex, tableNames) for e in list]
        if t isa JSON3.Object
            push!(tables, LootTable(n, [mk(t.loot)], Int32(getnum(t, :min, 1)), Int32(getnum(t, :max, 1))))
        elseif !isempty(t) && first(t) isa JSON3.Array
            push!(tables, LootTable(n, [mk(g) for g in t], 1, 1))
        else
            push!(tables, LootTable(n, [mk(t)], 1, 1))
        end
    end
    tables, tableNames
end

function load_data(dir::String)
    ammos = AmmoDef[]
    for a in readjson(dir, "ammos.json")
        c = get(a, :characteristicColor, nothing)
        col = c === nothing ? (0xff, 0xff, 0xff) : hsl(num(c.hue), num(c.saturation), num(c.lightness))
        push!(ammos, AmmoDef(String(a.idString), String(a.name), col))
    end
    ammoIndex = Dict(a.id => i for (i, a) in enumerate(ammos))
    guns = load_guns(dir, ammoIndex)
    gunIndex = Dict(g.id => i for (i, g) in enumerate(guns))

    f = first(m for m in readjson(dir, "melees.json") if m.idString == "fists")
    fists = MeleeDef(num(f.damage), getnum(f, :obstacleMultiplier, 1), num(f.radius), num(f.offset.x),
                     num(f.cooldown), getnum(f, :speedMultiplier, 1))

    tables, tableIndex = load_tables(dir, guns, gunIndex, ammoIndex)

    obstacles = Dict(String(d.idString) => d for d in readjson(dir, "obstacles.json"))
    infos = ObstacleInfo[]; infoIndex = Dict{String,Int}()
    for (id, d) in obstacles
        lt = getbool(d, :hasLoot) ? get(tableIndex, String(something(get(d, :lootTable, nothing), id)), 0) : 0
        sc = get(d, :scale, nothing)
        fr = get(d, :frames, nothing)
        res = fr === nothing ? "" : String(something(get(fr, :residue, nothing), ""))
        push!(infos, ObstacleInfo(id, String(get(d, :material, "stone")), Int32(lt),
                                  Float32(sc === nothing ? 1 : getnum(sc, :destroy, 1)), res))
        infoIndex[id] = length(infos)
    end
    buildings = Dict(String(d.idString) => d for d in readjson(dir, "buildings.json"))
    stages = [GasStage(Int(s.state), num(s.duration), num(s.oldRadius), num(s.newRadius), num(s.dps))
              for s in readjson(dir, "gasStages.json")]
    gc = readjson(dir, "gameConstants.json")
    mapdef = readjson(dir, "map_normal.json")
    ground = Int(getnum(get(mapdef, :loots, (;)), :ground_loot, 0))
    GameData(dir, guns, gunIndex, ammos, ammoIndex, fists, tables, tableIndex, obstacles, infos, infoIndex,
             buildings, stages, num(gc.player.radius), num(gc.player.baseSpeed),
             num(gc.gas.damageScaleFactor), num(gc.gas.unscaledDamageDist), ground, num(gc.player.maxMouseDist))
end

end

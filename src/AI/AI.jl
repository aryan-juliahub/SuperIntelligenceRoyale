module AI

using Random
using ..Data
using ..Sim
using ..Sim: World, raycast, los, F_MOVE, F_BULLET, CELL, SLOT_FISTS, active_gun, loot_radius, PICKUP_SLACK

export Brains, update!, reset_brains!

const ENGAGE_R = 60.0
const LOOT_R = 140.0
const LOOK = 7.0                 # avoidance whisker length
const THINK_EVERY = 4            # ticks between bot decisions (staggered)

const S_LOOT = 0x01
const S_ENGAGE = 0x02
const S_FLEE = 0x03
const S_WANDER = 0x04

struct Brains
    state::Vector{UInt8}
    target::Vector{Int32}
    seeing::Vector{Bool}
    reactAt::Vector{Float64}
    lootItem::Vector{Int32}      # loot pool slot being walked to
    lootObs::Vector{Int32}       # crate being opened
    skipItem::Vector{Int32}; skipObs::Vector{Int32}
    mx::Vector{Float64}; my::Vector{Float64}
    strafe::Vector{Float64}; strafeUntil::Vector{Float64}
    aimErr::Vector{Float64}
    stuckX::Vector{Float64}; stuckY::Vector{Float64}
    unstuckUntil::Vector{Float64}
    ux::Vector{Float64}; uy::Vector{Float64}
end

function Brains(n)
    f() = zeros(Float64, n); i() = zeros(Int32, n)
    Brains(fill(S_WANDER, n), i(), fill(false, n), f(), i(), i(), i(), i(), f(), f(), fill(1.0, n), f(), f(), f(), f(), f(), f(), f())
end

function reset_brains!(br::Brains, w::World)
    fill!(br.state, S_WANDER); fill!(br.target, 0); fill!(br.seeing, false); fill!(br.reactAt, 0)
    fill!(br.lootItem, 0); fill!(br.lootObs, 0); fill!(br.skipItem, 0); fill!(br.skipObs, 0)
    fill!(br.mx, 0); fill!(br.my, 0); fill!(br.strafeUntil, 0); fill!(br.unstuckUntil, 0)
    copyto!(br.stuckX, w.pl.x); copyto!(br.stuckY, w.pl.y)
    br
end

@inline function norm2(x, y)
    l = hypot(x, y); l < 1e-9 ? (0.0, 0.0) : (x / l, y / l)
end

"""A direction is clear if three parallel whiskers (centre and both shoulders) hit nothing that blocks movement."""
function clear_dir(w::World, x, y, dx, dy)
    R = w.data.playerRadius
    px = -dy * R; py = dx * R
    ex = dx * LOOK; ey = dy * LOOK
    isinf(raycast(w, x, y, x + ex, y + ey, F_MOVE, true)[1]) &&
        isinf(raycast(w, x + px, y + py, x + px + ex, y + py + ey, F_MOVE, true)[1]) &&
        isinf(raycast(w, x - px, y - py, x - px + ex, y - py + ey, F_MOVE, true)[1])
end

const STEER_ANGLES = (0.0, 0.5, -0.5, 1.0, -1.0, 1.6, -1.6, 2.3, -2.3)

"""The first clear direction fanning out from (dx, dy), or (dx, dy) itself when all are blocked."""
function steer(w::World, x, y, dx, dy)
    (dx == 0 && dy == 0) && return (0.0, 0.0)
    for a in STEER_ANGLES
        s, c = sincos(a)
        rx = dx * c - dy * s; ry = dx * s + dy * c
        clear_dir(w, x, y, rx, ry) && return (rx, ry)
    end
    (dx, dy)
end

"""Nearest of the three closest live players within `ENGAGE_R` that `i` can see, or 0."""
function find_target(w::World, i)
    pl = w.pl; G = w.grid
    x = pl.x[i]; y = pl.y[i]
    r = ENGAGE_R
    b1 = b2 = b3 = Inf; j1 = j2 = j3 = Int32(0)
    cx0 = clamp(floor(Int, (x - r) / CELL), 0, G.nx - 1); cx1 = clamp(floor(Int, (x + r) / CELL), 0, G.nx - 1)
    cy0 = clamp(floor(Int, (y - r) / CELL), 0, G.ny - 1); cy1 = clamp(floor(Int, (y + r) / CELL), 0, G.ny - 1)
    @inbounds for cy in cy0:cy1, cx in cx0:cx1
        c = cy * G.nx + cx + 1
        for q in w.pcStart[c]+1:w.pcStart[c+1]
            j = w.pcItems[q]
            (j == i || !pl.alive[j]) && continue
            d2 = (pl.x[j] - x)^2 + (pl.y[j] - y)^2
            d2 > r * r && continue
            if d2 < b1
                b3, j3 = b2, j2; b2, j2 = b1, j1; b1, j1 = d2, j
            elseif d2 < b2
                b3, j3 = b2, j2; b2, j2 = d2, j
            elseif d2 < b3
                b3, j3 = d2, j
            end
        end
    end
    for j in (j1, j2, j3)
        j == 0 && break
        los(w, x, y, pl.x[j], pl.y[j]) && return Int32(j)
    end
    Int32(0)
end

@inline function gun_ammo(w::World, i, s)
    pl = w.pl; g = pl.gun[s, i]
    g == 0 ? 0 : Int(pl.mag[s, i]) + Int(pl.ammo[w.data.guns[g].ammo, i])
end
@inline has_ammo(w::World, i) = gun_ammo(w, i, 1) > 0 || gun_ammo(w, i, 2) > 0

"""Whether loot item `k` is worth walking to: a gun for an empty slot, or ammo for a held gun."""
function wants(w::World, i, k)
    lp = w.loot; pl = w.pl
    if lp.kind[k] == LOOT_GUN
        return pl.gun[1, i] == 0 || pl.gun[2, i] == 0
    else
        a = lp.item[k]
        for s in 1:2
            g = pl.gun[s, i]
            g != 0 && w.data.guns[g].ammo == a && pl.ammo[a, i] < 3 * w.data.guns[g].capacity && return true
        end
        return false
    end
end

"""Choose the nearest wanted loot item, or failing that the nearest crate; sets lootItem/lootObs."""
function pick_loot!(br::Brains, w::World, i)
    pl = w.pl; lp = w.loot; gs = w.gas
    x = pl.x[i]; y = pl.y[i]
    safe2 = (gs.newR * 0.9)^2
    best = LOOT_R^2; bk = 0
    @inbounds for k in 1:w.lootHw
        lp.alive[k] || continue
        k == br.skipItem[i] && continue
        d2 = (lp.x[k] - x)^2 + (lp.y[k] - y)^2
        d2 >= best && continue
        (lp.x[k] - gs.newX)^2 + (lp.y[k] - gs.newY)^2 > safe2 && continue
        wants(w, i, k) && ((best, bk) = (d2, k))
    end
    bo = 0
    if pl.gun[1, i] == 0 || pl.gun[2, i] == 0 || !has_ammo(w, i)
        bestO = bk == 0 ? LOOT_R^2 : best * 0.5
        @inbounds for k in eachindex(w.lootObs)
            o = w.lootObs[k]
            w.obsAlive[o] || continue
            o == br.skipObs[i] && continue
            d2 = (w.obsX[o] - x)^2 + (w.obsY[o] - y)^2
            d2 >= bestO && continue
            (w.obsX[o] - gs.newX)^2 + (w.obsY[o] - gs.newY)^2 > safe2 && continue
            bestO = d2; bo = o
        end
    end
    if bo != 0
        br.lootObs[i] = bo; br.lootItem[i] = 0
    else
        br.lootItem[i] = bk; br.lootObs[i] = 0
    end
end

function think!(br::Brains, w::World, i)
    pl = w.pl; gs = w.gas
    x = pl.x[i]; y = pl.y[i]
    outside = hypot(x - gs.curX, y - gs.curY) > gs.curR - 4
    outsideNext = gs.state != 0 && hypot(x - gs.newX, y - gs.newY) > gs.newR * 0.85
    t = find_target(w, i)
    t != br.target[i] && t != 0 && (br.reactAt[i] = w.now + 250 + 400 * rand(w.rng))
    br.target[i] = t; br.seeing[i] = t != 0
    br.aimErr[i] = 0.06 * randn(w.rng)
    armed = has_ammo(w, i)
    dist = t == 0 ? Inf : hypot(pl.x[t] - x, pl.y[t] - y)
    dx = 0.0; dy = 0.0
    if outside || (t == 0 && outsideNext)
        br.state[i] = S_FLEE
        dx, dy = norm2(gs.newX - x, gs.newY - y)
    elseif t != 0 && (armed || dist < 14)
        br.state[i] = S_ENGAGE
        ux, uy = norm2(pl.x[t] - x, pl.y[t] - y)
        g = active_gun(pl, i)
        pref = g == 0 ? 0.0 : clamp(0.5 * w.data.guns[g].range, 15.0, 40.0)
        radial = dist > pref + 6 ? 1.0 : dist < pref - 6 ? -1.0 : 0.0
        if w.now >= br.strafeUntil[i]
            br.strafe[i] = rand(w.rng) < 0.5 ? -1.0 : 1.0
            br.strafeUntil[i] = w.now + 600 + 1000 * rand(w.rng)
        end
        st = g == 0 ? 0.3 : 0.8
        dx, dy = norm2(radial * ux - br.strafe[i] * uy * st, radial * uy + br.strafe[i] * ux * st)
    else
        k = br.lootItem[i]; o = br.lootObs[i]
        stale = (k == 0 && o == 0) || (k != 0 && !w.loot.alive[k]) || (o != 0 && !w.obsAlive[o])
        stale && pick_loot!(br, w, i)
        k = br.lootItem[i]; o = br.lootObs[i]
        if k != 0
            br.state[i] = S_LOOT
            dx, dy = norm2(w.loot.x[k] - x, w.loot.y[k] - y)
        elseif o != 0
            br.state[i] = S_LOOT
            d = hypot(w.obsX[o] - x, w.obsY[o] - y)
            dx, dy = d < w.obsRadius[o] + 3.5 ? (0.0, 0.0) : norm2(w.obsX[o] - x, w.obsY[o] - y)
        else
            br.state[i] = S_WANDER
            dx, dy = norm2(gs.newX - x + 1e-3, gs.newY - y)
        end
    end
    if w.now < br.unstuckUntil[i]
        dx = br.ux[i]; dy = br.uy[i]
    end
    br.mx[i], br.my[i] = steer(w, x, y, dx, dy)
end

"""Every second: a bot that barely moved while trying to walks a random way for 1.5 s and drops its loot goal."""
function stuck_check!(br::Brains, w::World, i)
    pl = w.pl
    moved = hypot(pl.x[i] - br.stuckX[i], pl.y[i] - br.stuckY[i])
    if moved < 3 && (br.mx[i] != 0 || br.my[i] != 0) && br.state[i] != S_ENGAGE
        a = 2π * rand(w.rng)
        br.ux[i] = cos(a); br.uy[i] = sin(a); br.unstuckUntil[i] = w.now + 1500
        br.skipItem[i] = br.lootItem[i]; br.lootItem[i] = 0
        br.skipObs[i] = br.lootObs[i]; br.lootObs[i] = 0
    end
    br.stuckX[i] = pl.x[i]; br.stuckY[i] = pl.y[i]
end

"""Pick the slot to hold: the loaded gun with most ammo, else fists."""
function choose_slot(w::World, i)
    a1 = gun_ammo(w, i, 1); a2 = gun_ammo(w, i, 2)
    (a1 == 0 && a2 == 0) && return SLOT_FISTS
    a1 >= a2 ? Int8(1) : Int8(2)
end

"""Per-tick intents from the brain: movement, aim, trigger, reload, slot and pickup."""
function control!(br::Brains, w::World, i)
    pl = w.pl
    x = pl.x[i]; y = pl.y[i]
    pl.inMX[i] = br.mx[i]; pl.inMY[i] = br.my[i]
    pl.inAttack[i] = false
    want = choose_slot(w, i)
    cur = pl.active[i]
    keep = cur != SLOT_FISTS && gun_ammo(w, i, cur) > 0
    (!keep && want != cur) && (pl.inSlot[i] = want)
    g = active_gun(pl, i)
    t = br.target[i]
    st = br.state[i]
    if st == S_ENGAGE && t != 0 && pl.alive[t]
        dx = pl.x[t] - x; dy = pl.y[t] - y
        pl.inAim[i] = atan(dy, dx) + br.aimErr[i]
        d2 = dx * dx + dy * dy
        inrange = g == 0 ? d2 < 4.5^2 : d2 < (0.9 * w.data.guns[g].range)^2
        pl.inAttack[i] = br.seeing[i] && inrange && w.now >= br.reactAt[i]
        g == 0 && (pl.inMX[i] = dx; pl.inMY[i] = dy)
        return
    end
    o = br.lootObs[i]; k = br.lootItem[i]
    if st == S_LOOT && o != 0 && w.obsAlive[o]
        dx = w.obsX[o] - x; dy = w.obsY[o] - y
        d = hypot(dx, dy)
        pl.inAim[i] = atan(dy, dx)
        reach = w.obsRadius[o] + 3.5
        if g != 0 && pl.mag[pl.active[i], i] > 0
            pl.inAttack[i] = d < 25
        else
            pl.inAttack[i] = d < reach
        end
        d < reach - 1 && (pl.inMX[i] = 0.0; pl.inMY[i] = 0.0)
    elseif st == S_LOOT && k != 0 && w.loot.alive[k]
        lp = w.loot
        dx = lp.x[k] - x; dy = lp.y[k] - y
        (br.mx[i] != 0 || br.my[i] != 0) && (pl.inAim[i] = atan(br.my[i], br.mx[i]))
        r = w.data.playerRadius + loot_radius(lp.kind[k]) + PICKUP_SLACK - 0.3
        if dx * dx + dy * dy < r * r
            pl.inInteract[i] = true
            pl.inMX[i] = dx; pl.inMY[i] = dy
        end
    elseif br.mx[i] != 0 || br.my[i] != 0
        pl.inAim[i] = atan(br.my[i], br.mx[i])
    end
    if g != 0
        s = pl.active[i]; gd = w.data.guns[g]
        pl.mag[s, i] < gd.capacity && pl.ammo[gd.ammo, i] > 0 && (st != S_ENGAGE || pl.mag[s, i] == 0) && (pl.inReload[i] = true)
    end
end

function update!(br::Brains, w::World)
    pl = w.pl
    ph = w.tick % THINK_EVERY
    @inbounds for i in 1:w.n
        (pl.alive[i] && pl.isBot[i]) || continue
        i % THINK_EVERY == ph && think!(br, w, i)
        (w.tick + i) % 40 == 0 && stuck_check!(br, w, i)
        control!(br, w, i)
    end
    nothing
end

end

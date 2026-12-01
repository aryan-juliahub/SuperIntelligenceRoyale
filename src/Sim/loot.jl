@inline loot_radius(kind) = kind == LOOT_GUN ? GUN_LOOT_R : AMMO_LOOT_R

function add_loot!(w::World, kind, item, count, x, y)
    lp = w.loot
    if w.nfree > 0
        k = Int(lp.free[w.nfree]); w.nfree -= 1
    elseif w.lootHw < MAX_LOOT
        k = w.lootHw += 1
    else
        return 0
    end
    @inbounds begin
        lp.x[k] = clamp(x, 1.0, w.width - 1); lp.y[k] = clamp(y, 1.0, w.height - 1)
        lp.kind[k] = kind; lp.item[k] = item; lp.count[k] = count; lp.alive[k] = true
    end
    k
end

function remove_loot!(w::World, k)
    w.loot.alive[k] = false
    w.nfree += 1; w.loot.free[w.nfree] = k
    nothing
end

"""Spawn position jittered around (x, y) so stacked drops stay individually visible."""
@inline function jitter(w::World, x, y, r)
    a = 2π * rand(w.rng); d = r * sqrt(rand(w.rng))
    x + d * cos(a), y + d * sin(a)
end

function weighted_pick(rng, grp::Vector{LootEntry})
    tot = 0.0
    @inbounds for e in grp; tot += e.weight; end
    r = rand(rng) * tot
    @inbounds for e in grp
        r -= e.weight
        r <= 0 && return e
    end
    @inbounds grp[end]
end

function spawn_entry!(w::World, e::LootEntry, x, y, depth)
    if e.kind == LOOT_GUN
        jx, jy = jitter(w, x, y, 1.5)
        add_loot!(w, LOOT_GUN, e.idx, Int32(1), jx, jy)
        gd = w.data.guns[e.idx]
        if gd.ammoSpawn > 0
            jx, jy = jitter(w, x, y, 2.5)
            add_loot!(w, LOOT_AMMO, gd.ammo, gd.ammoSpawn, jx, jy)
        end
    elseif e.kind == LOOT_AMMO
        jx, jy = jitter(w, x, y, 2.0)
        add_loot!(w, LOOT_AMMO, e.idx, e.count, jx, jy)
    elseif e.kind == LOOT_TABLE && e.idx != 0
        spawn_table!(w, Int(e.idx), x, y, depth + 1)
    end
    nothing
end

function spawn_table!(w::World, t::Int, x, y, depth)
    depth > 8 && return
    T = w.data.tables[t]
    lo = Int(T.minPicks); hi = Int(T.maxPicks)
    picks = hi > lo ? lo + floor(Int, rand(w.rng) * (hi - lo + 1)) : lo
    for grp in T.groups
        isempty(grp) && continue
        for _ in 1:picks
            spawn_entry!(w, weighted_pick(w.rng, grp), x, y, depth)
        end
    end
    nothing
end

"""Nearest live loot item a player at (x, y) can pick up, or 0."""
function pickup_candidate(w::World, x, y)
    lp = w.loot; R = w.data.playerRadius
    best = Inf; bk = 0
    @inbounds for k in 1:w.lootHw
        lp.alive[k] || continue
        r = R + loot_radius(lp.kind[k]) + PICKUP_SLACK
        d2 = (lp.x[k] - x)^2 + (lp.y[k] - y)^2
        (d2 < r * r && d2 < best) && ((best, bk) = (d2, k))
    end
    bk
end

"""Pick up loot item `k`: ammo stacks into reserves; a gun fills an empty slot or swaps with the held one."""
function pickup!(w::World, i, k)
    lp = w.loot; pl = w.pl
    kind = lp.kind[k]; item = lp.item[k]
    if kind == LOOT_AMMO
        pl.ammo[item, i] += lp.count[k]
        remove_loot!(w, k)
    elseif kind == LOOT_GUN
        s = pl.gun[1, i] == 0 ? 1 : pl.gun[2, i] == 0 ? 2 : (pl.active[i] == SLOT_FISTS ? 1 : Int(pl.active[i]))
        old = pl.gun[s, i]
        x = lp.x[k]; y = lp.y[k]
        remove_loot!(w, k)
        if old != 0
            pl.ammo[w.data.guns[old].ammo, i] += pl.mag[s, i]
            add_loot!(w, LOOT_GUN, old, Int32(1), x, y)
        end
        pl.gun[s, i] = item; pl.mag[s, i] = 0
        if pl.active[i] == SLOT_FISTS || pl.active[i] == s
            equip!(w, i, Int8(s))
        end
    end
    emit!(w.events, EV_PICKUP, pl.x[i], pl.y[i], i, kind, item)
    nothing
end

"""Drop everything a dead player carried."""
function drop_inventory!(w::World, i)
    pl = w.pl
    x = pl.x[i]; y = pl.y[i]
    for s in 1:2
        g = pl.gun[s, i]
        g == 0 && continue
        pl.ammo[w.data.guns[g].ammo, i] += pl.mag[s, i]
        jx, jy = jitter(w, x, y, 2.0)
        add_loot!(w, LOOT_GUN, g, Int32(1), jx, jy)
        pl.gun[s, i] = 0; pl.mag[s, i] = 0
    end
    @inbounds for a in axes(pl.ammo, 1)
        c = pl.ammo[a, i]
        c <= 0 && continue
        jx, jy = jitter(w, x, y, 3.0)
        add_loot!(w, LOOT_AMMO, Int32(a), c, jx, jy)
        pl.ammo[a, i] = 0
    end
    nothing
end

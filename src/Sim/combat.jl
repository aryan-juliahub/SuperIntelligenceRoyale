@inline active_gun(pl::Players, i) = (s = pl.active[i]; s == SLOT_FISTS ? Int32(0) : @inbounds pl.gun[s, i])

function equip!(w::World, i, s::Int8)
    pl = w.pl
    (s == SLOT_FISTS || (1 <= s <= 2 && pl.gun[s, i] != 0)) || return
    s == pl.active[i] && return
    pl.active[i] = s
    pl.reloadEnd[i] = 0; pl.burst[i] = 0
    g = active_gun(pl, i)
    pl.switchEnd[i] = w.now + (g == 0 ? FIST_SWITCH : w.data.guns[g].switchDelay)
    emit!(w.events, EV_SWITCH, pl.x[i], pl.y[i], i, g)
end

function damage!(w::World, i, amount, src, weapon)
    pl = w.pl
    pl.alive[i] || return
    pl.health[i] -= amount
    pl.lastHurt[i] = w.now
    src > 0 && (pl.damageDealt[src] += amount)
    if pl.health[i] <= 0
        pl.health[i] = 0; pl.alive[i] = false; pl.deathTick[i] = w.tick
        pl.killer[i] = src; pl.place[i] = w.alive
        w.alive -= 1
        src > 0 && src != i && (pl.kills[src] += 1)
        emit!(w.events, EV_KILL, pl.x[i], pl.y[i], i, src, weapon)
        drop_inventory!(w, i)
        if w.alive <= 1 && !w.over
            w.over = true
            @inbounds for j in 1:w.n
                pl.alive[j] && (w.winner = j; pl.place[j] = 1)
            end
            emit!(w.events, EV_WIN, 0f0, 0f0, w.winner)
        end
    end
end

function damage_obstacle!(w::World, o, amount)
    isinf(w.obsHealth[o]) && return
    info = w.obsInfo[o]
    w.obsHealth[o] -= amount
    if w.obsHealth[o] <= 0
        w.obsAlive[o] = false
        emit!(w.events, EV_DESTROY_OBS, w.obsX[o], w.obsY[o], o, info)
        if info != 0
            t = w.data.obstacleInfos[info].lootTable
            t != 0 && spawn_table!(w, Int(t), w.obsX[o], w.obsY[o], 0)
        end
    else
        emit!(w.events, EV_HIT_OBS, w.obsX[o], w.obsY[o], o, info)
    end
end

function fire!(w::World, i, g)
    pl = w.pl; gd = w.data.guns[g]; R = w.data.playerRadius
    spread = pl.moving[i] ? gd.moveSpread : gd.shotSpread
    s, c = sincos(pl.rot[i])
    x = pl.x[i]; y = pl.y[i]
    sx = x + c * (R + gd.length * 0.5); sy = y + s * (R + gd.length * 0.5)
    isinf(raycast(w, x, y, sx, sy, F_BULLET, true)[1]) || ((sx, sy) = (x, y))
    bl = w.bl
    for _ in 1:gd.bulletCount
        w.nb >= MAX_BULLETS && break
        a = pl.rot[i] + (2rand(w.rng) - 1) * spread
        k = w.nb += 1
        jx = sx; jy = sy
        gd.jitter > 0 && ((jx, jy) = jitter(w, sx, sy, gd.jitter))
        @inbounds begin
            bl.x[k] = jx; bl.y[k] = jy; bl.ox[k] = jx; bl.oy[k] = jy
            bl.dx[k] = cos(a); bl.dy[k] = sin(a); bl.speed[k] = gd.speed; bl.maxd[k] = gd.range
            bl.damage[k] = gd.damage; bl.obsMult[k] = gd.obstacleMult; bl.shooter[k] = i; bl.gun[k] = g
        end
        w.shots += 1
    end
    pl.lastShot[i] = w.now
    pl.recoilEnd[i] = w.now + gd.recoilDuration; pl.recoilMult[i] = gd.recoilMult
    emit!(w.events, EV_SHOT, x, y, i, g)
end

"""A punch hits the nearest live player in the fist circle, otherwise the first obstacle in it."""
function punch!(w::World, i)
    pl = w.pl; f = w.data.fists
    s, c = sincos(pl.rot[i])
    hx = pl.x[i] + c * f.offset; hy = pl.y[i] + s * f.offset
    R = w.data.playerRadius
    best = Inf; bj = 0
    @inbounds for j in 1:w.n
        (j == i || !pl.alive[j]) && continue
        d2 = (pl.x[j] - hx)^2 + (pl.y[j] - hy)^2
        (d2 < (f.radius + R)^2 && d2 < best) && ((best, bj) = (d2, j))
    end
    pl.punchAt[i] = w.now; pl.punchLeft[i] = rand(w.rng) < 0.5
    emit!(w.events, EV_PUNCH, pl.x[i], pl.y[i], i)
    if bj != 0
        emit!(w.events, EV_HIT_PLAYER, pl.x[bj], pl.y[bj], bj, i)
        damage!(w, bj, f.damage, i, 0)
        return
    end
    o = circle_hit_obstacle(w, hx, hy, f.radius, F_MOVE | F_BULLET)
    o != 0 && damage_obstacle!(w, o, f.damage * f.obstacleMult)
    nothing
end

function start_reload!(w::World, i, g)
    pl = w.pl; gd = w.data.guns[g]; s = pl.active[i]
    (pl.reloadEnd[i] != 0 || pl.mag[s, i] >= gd.capacity || pl.ammo[gd.ammo, i] <= 0) && return
    full = gd.fullReloadTime > 0 && pl.mag[s, i] <= 0
    pl.reloadEnd[i] = w.now + (full ? gd.fullReloadTime : gd.reloadTime)
    emit!(w.events, EV_RELOAD, pl.x[i], pl.y[i], i, g)
end

function finish_reload!(w::World, i, g)
    pl = w.pl; gd = w.data.guns[g]; s = pl.active[i]
    full = gd.fullReloadTime > 0 && pl.mag[s, i] <= 0
    want = gd.shotsPerReload > 0 && !full ? min(gd.shotsPerReload, gd.capacity - pl.mag[s, i]) : gd.capacity - pl.mag[s, i]
    load = min(want, pl.ammo[gd.ammo, i])
    pl.mag[s, i] += load; pl.ammo[gd.ammo, i] -= load
    pl.reloadEnd[i] = 0
    emit!(w.events, EV_RELOADED, pl.x[i], pl.y[i], i, g)
    gd.shotsPerReload > 0 && pl.mag[s, i] < gd.capacity && start_reload!(w, i, g)
end

"""Slot switching, reloading and attacking for one player from its intents."""
function act!(w::World, i)
    pl = w.pl
    sl = pl.inSlot[i]
    sl != 0 && equip!(w, i, sl)
    g = active_gun(pl, i)
    attack = pl.inAttack[i]
    pressed = attack && !pl.prevAttack[i]
    pl.prevAttack[i] = attack
    if g == 0
        if attack && w.now >= pl.nextFire[i] && w.now >= pl.switchEnd[i]
            punch!(w, i)
            pl.nextFire[i] = w.now + w.data.fists.cooldown
        end
        return
    end
    gd = w.data.guns[g]; s = pl.active[i]
    if pl.reloadEnd[i] != 0
        if attack && gd.shotsPerReload > 0 && pl.mag[s, i] > 0
            pl.reloadEnd[i] = 0                       # shell-by-shell reloads yield to the trigger
        elseif w.now >= pl.reloadEnd[i]
            finish_reload!(w, i, g)
        end
    end
    pl.inReload[i] && pl.reloadEnd[i] == 0 && w.now >= pl.nextFire[i] && start_reload!(w, i, g)
    if attack && pl.reloadEnd[i] == 0 && w.now >= pl.nextFire[i] && w.now >= pl.switchEnd[i]
        if pl.mag[s, i] > 0
            if gd.fireMode != FIRE_SINGLE || pressed || pl.isBot[i]
                fire!(w, i, g)
                pl.mag[s, i] -= 1
                pl.nextFire[i] = w.now + gd.fireDelay
                if gd.burstShots > 0
                    pl.burst[i] += 1
                    pl.burst[i] >= gd.burstShots && (pl.burst[i] = 0; pl.nextFire[i] = w.now + gd.burstCooldown)
                end
            end
        elseif pressed
            emit!(w.events, EV_EMPTY, pl.x[i], pl.y[i], i, g)
        end
    end
    # an empty magazine reloads itself once the last shot's delay has passed
    pl.mag[s, i] <= 0 && pl.reloadEnd[i] == 0 && w.now >= pl.nextFire[i] && start_reload!(w, i, g)
    nothing
end

function update_bullets!(w::World)
    bl = w.bl; pl = w.pl; G = w.grid; R = w.data.playerRadius
    k = 1
    @inbounds while k <= w.nb
        x = bl.x[k]; y = bl.y[k]
        step = bl.speed[k] * DT
        trav = hypot(x - bl.ox[k], y - bl.oy[k])
        dead = false
        if trav + step >= bl.maxd[k]
            step = max(bl.maxd[k] - trav, 0.0); dead = true
        end
        nx = x + bl.dx[k] * step; ny = y + bl.dy[k] * step
        dx = nx - x; dy = ny - y
        tO, si = raycast(w, x, y, nx, ny, F_BULLET, false)
        tP = Inf; hitP = 0
        cx0 = clamp(floor(Int, (min(x, nx) - R) / CELL), 0, G.nx - 1); cx1 = clamp(floor(Int, (max(x, nx) + R) / CELL), 0, G.nx - 1)
        cy0 = clamp(floor(Int, (min(y, ny) - R) / CELL), 0, G.ny - 1); cy1 = clamp(floor(Int, (max(y, ny) + R) / CELL), 0, G.ny - 1)
        for cy in cy0:cy1, cx in cx0:cx1
            c = cy * G.nx + cx + 1
            for q in w.pcStart[c]+1:w.pcStart[c+1]
                j = w.pcItems[q]
                (j == bl.shooter[k] || !pl.alive[j]) && continue
                t = seg_circle(x, y, dx, dy, pl.x[j], pl.y[j], R)
                t < tP && ((tP, hitP) = (t, j))
            end
        end
        if hitP != 0 && tP <= tO
            emit!(w.events, EV_HIT_PLAYER, pl.x[hitP], pl.y[hitP], hitP, bl.shooter[k])
            damage!(w, hitP, bl.damage[k], bl.shooter[k], bl.gun[k]); w.hits += 1; dead = true
            nx = x + dx * tP; ny = y + dy * tP
        elseif si != 0
            damage_obstacle!(w, w.shapes[si].owner, bl.damage[k] * bl.obsMult[k])
            dead = true
            nx = x + dx * tO; ny = y + dy * tO
        end
        if dead || nx < 0 || ny < 0 || nx > w.width || ny > w.height
            n = w.nb
            bl.x[k] = bl.x[n]; bl.y[k] = bl.y[n]; bl.dx[k] = bl.dx[n]; bl.dy[k] = bl.dy[n]
            bl.ox[k] = bl.ox[n]; bl.oy[k] = bl.oy[n]; bl.speed[k] = bl.speed[n]; bl.maxd[k] = bl.maxd[n]
            bl.damage[k] = bl.damage[n]; bl.obsMult[k] = bl.obsMult[n]; bl.shooter[k] = bl.shooter[n]; bl.gun[k] = bl.gun[n]
            w.nb -= 1
        else
            bl.x[k] = nx; bl.y[k] = ny; k += 1
        end
    end
end

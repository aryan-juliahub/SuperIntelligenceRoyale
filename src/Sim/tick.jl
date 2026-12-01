@inline pcell(w, x, y) = clamp(floor(Int, y / CELL), 0, w.grid.ny - 1) * w.grid.nx + clamp(floor(Int, x / CELL), 0, w.grid.nx - 1) + 1

function build_player_grid!(w::World)
    pl = w.pl
    fill!(w.pcCount, 0)
    @inbounds for i in 1:w.n
        pl.alive[i] || continue
        c = pcell(w, pl.x[i], pl.y[i]); w.pcCount[c] += 1
    end
    w.pcStart[1] = 0
    @inbounds for c in 1:length(w.pcCount); w.pcStart[c+1] = w.pcStart[c] + w.pcCount[c]; w.pcCount[c] = w.pcStart[c]; end
    @inbounds for i in 1:w.n
        pl.alive[i] || continue
        c = pcell(w, pl.x[i], pl.y[i]); w.pcCount[c] += 1; w.pcItems[w.pcCount[c]] = i
    end
end

"""Current movement speed in units/ms: base speed scaled by the held item and recoil."""
function speed_of(w::World, i)
    pl = w.pl
    g = active_gun(pl, i)
    item = g == 0 ? w.data.fists.speedMult : w.data.guns[g].speedMult
    recoil = w.now < pl.recoilEnd[i] ? pl.recoilMult[i] : 1.0
    w.data.baseSpeed * item * recoil
end

function move!(w::World, i)
    pl = w.pl; R = w.data.playerRadius
    mx = pl.inMX[i]; my = pl.inMY[i]
    l = hypot(mx, my)
    l > 1 && (mx /= l; my /= l)
    sp = speed_of(w, i) * DT
    ox = pl.x[i]; oy = pl.y[i]
    x = ox + mx * sp; y = oy + my * sp
    if mx != 0 || my != 0
        n = gather!(w, x - R - 1, y - R - 1, x + R + 1, y + R + 1, F_MOVE)
        for _ in 1:10
            collided = false
            @inbounds for k in 1:n
                c, x2, y2 = resolve(w, w.shapes[w.cand[k]], x, y, R)
                c && (collided = true; x = x2; y = y2)
            end
            collided || break
        end
    end
    x = clamp(x, R, w.width - R); y = clamp(y, R, w.height - R)
    pl.moving[i] = x != ox || y != oy
    pl.x[i] = x; pl.y[i] = y
    pl.rot[i] = pl.inAim[i]
end

function tick!(w::World)
    w.tick == 0 && advance_gas!(w)
    gas_tick!(w)
    build_player_grid!(w)
    update_bullets!(w)
    pl = w.pl
    @inbounds for i in 1:w.n
        pl.alive[i] || continue
        move!(w, i)
        act!(w, i)
        if pl.inInteract[i]
            k = pickup_candidate(w, pl.x[i], pl.y[i])
            k != 0 && pickup!(w, i, k)
        end
        pl.inSlot[i] = 0; pl.inReload[i] = false; pl.inInteract[i] = false
    end
    w.now += DT
    w.tick += 1
    nothing
end

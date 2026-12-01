function advance_gas!(w::World)
    gs = w.gas; stages = w.data.gasStages
    gs.stage + 2 > length(stages) && return
    st = stages[gs.stage+2]
    gs.stage += 1; gs.state = st.state; gs.duration = st.duration; gs.ratio = 0; gs.countdownStart = w.now
    if st.state == 1
        gs.oldX = gs.newX; gs.oldY = gs.newY
        if st.newRadius != 0
            a = 2π * rand(w.rng); rr = (st.oldRadius - st.newRadius) * w.mapSize * sqrt(rand(w.rng))
            rad = st.newRadius * w.mapSize * 0.75
            gs.newX = clamp(gs.oldX + rr * cos(a), rad, w.width - rad)
            gs.newY = clamp(gs.oldY + rr * sin(a), rad, w.height - rad)
        end
        gs.curX = gs.oldX; gs.curY = gs.oldY; gs.curR = st.oldRadius * w.mapSize
    end
    gs.oldR = st.oldRadius * w.mapSize; gs.newR = st.newRadius * w.mapSize; gs.dps = st.dps
    gs.nextAdvance = st.duration > 0 ? w.now + 1000 * st.duration : Inf
end

"""Seconds until the gas changes state, or 0 when it is inactive or final."""
gas_seconds_left(w::World) = isinf(w.gas.nextAdvance) ? 0.0 : max(0.0, (w.gas.nextAdvance - w.now) / 1000)

function gas_tick!(w::World)
    gs = w.gas
    w.now >= gs.nextAdvance && advance_gas!(w)
    gs.state != 0 && gs.duration > 0 && (gs.ratio = (w.now - gs.countdownStart) / (1000 * gs.duration))
    if gs.state == 2
        r = clamp(gs.ratio, 0.0, 1.0)
        gs.curX = gs.oldX + (gs.newX - gs.oldX) * r; gs.curY = gs.oldY + (gs.newY - gs.oldY) * r
        gs.curR = gs.oldR + (gs.newR - gs.oldR) * r
    end
    if w.now - gs.lastDamage >= 1000
        gs.lastDamage = w.now
        pl = w.pl; d = w.data
        @inbounds for i in 1:w.n
            pl.alive[i] || continue
            into = hypot(pl.x[i] - gs.curX, pl.y[i] - gs.curY) - gs.curR
            into > 0 && damage!(w, i, gs.dps + max(into - d.gasUnscaledDist, 0.0) * d.gasDamageScale, 0, -1)
        end
    end
end

@inline in_gas(w::World, x, y) = hypot(x - w.gas.curX, y - w.gas.curY) > w.gas.curR

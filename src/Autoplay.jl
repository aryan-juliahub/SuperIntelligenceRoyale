const AP_WALK = 1
const AP_BRAIN = 2
const AP_HOLD = 3
const AP_TIMEOUT = 240.0          # seconds of play to meet every check

const SHOT_TITLE = 1
const SHOT_PLAY = 2
const SHOT_INSIDE = 3
const SHOT_DEAD = 4
const SHOT_WON = 5
const SHOT_DONE = 6
const SHOT_FACES = 7

Autoplay() = Autoplay(AP_WALK, 0, 0, 0, false, false, false, false, false, false, false, 0, 0, 0, 0, false,
                      SHOT_TITLE, 0, false, -1, "", String[])

function logp(a::Autoplay, app::App, msg)
    s = @sprintf("[%6.2fs] %s", app.t, msg)
    push!(a.log, s); println("AUTOPLAY ", s)
end

all_checks(a::Autoplay) = a.moved && a.pickedGun && a.fired && a.ammoDecreased && a.reloaded && a.damagedBot

function observe!(a::Autoplay, app::App, k::Int)
    ev = world(app).events
    kind = ev.kind[k]; p = ev.a[k]; b = ev.b[k]
    if kind == Sim.EV_PICKUP && p == 1
        if b == LOOT_GUN
            a.pickedGun || logp(a, app, "picked up gun " * app.data.guns[ev.c[k]].name)
            a.pickedGun = true
        else
            a.pickedAmmo || logp(a, app, "picked up ammo " * app.data.ammos[ev.c[k]].name)
            a.pickedAmmo = true
        end
    elseif kind == Sim.EV_SHOT && p == 1
        a.fired || logp(a, app, "fired " * app.data.guns[b].name)
        a.fired = true
    elseif kind == Sim.EV_RELOAD && p == 1 && a.fired
        a.reloaded || logp(a, app, "reload started after firing (R pressed)")
        a.reloaded = true
    elseif kind == Sim.EV_HIT_PLAYER && b == 1
        a.damagedBot || logp(a, app, "hit bot $(p)")
        a.damagedBot = true
    end
end

function aim_at!(app::App, tx, ty)
    sx, sy = Render.world_to_screen(app.cam, tx, ty)
    app.inp.mouseX = sx; app.inp.mouseY = sy
end

function nearest_bot(w::World)
    pl = w.pl; best = Inf; bj = 0
    for j in 2:w.n
        pl.alive[j] || continue
        d = hypot(pl.x[j] - pl.x[1], pl.y[j] - pl.y[1])
        d < best && ((best, bj) = (d, j))
    end
    bj
end

"""
One frame of scripted play. The human's slot in the bot brains decides (loot,
break crates, fight); its intents are turned into key presses, a mouse position
and button state, so everything reaches the sim through the human input path.
"""
function play_step!(a::Autoplay, app::App)
    w = world(app); pl = w.pl; inp = app.inp; br = app.match.brains
    pl.alive[1] || return
    pl.health[1] = max(pl.health[1], 100.0)       # scripted player is kept alive so every check can run
    if a.playT < 0
        a.playT = app.t; a.startX = pl.x[1]; a.startY = pl.y[1]; a.phase = AP_WALK; a.phaseT = app.t
    end
    if !a.moved && hypot(pl.x[1] - a.startX, pl.y[1] - a.startY) > 5
        a.moved = true; logp(a, app, @sprintf("moved %.1f units", hypot(pl.x[1] - a.startX, pl.y[1] - a.startY)))
    end
    if all_checks(a) && isempty(a.stats)
        a.stats = @sprintf("checks met: player damage dealt %.0f, kills %d, alive %d", pl.damageDealt[1], pl.kills[1], w.alive)
        logp(a, app, a.stats)
    end
    g = active_gun(pl, 1); s = pl.active[1]
    if g != 0
        m = Int(pl.mag[s, 1])
        if s == a.lastSlot && g == a.lastGun && m < a.lastMag && pl.reloadEnd[1] == 0
            a.ammoDecreased || logp(a, app, "magazine $(a.lastMag) -> $m")
            a.ammoDecreased = true
        end
        a.lastMag = m
    end
    a.lastSlot = s; a.lastGun = g
    inp.fire = false; inp.moveX = 0; inp.moveY = 0
    if a.phase == AP_HOLD
        return
    elseif a.phase == AP_WALK
        inp.moveY = -1
        app.t - a.phaseT > 1.5 && (a.phase = AP_BRAIN)
        return
    end
    a.frame += 1
    a.frame % 4 == 0 && AI.think!(br, w, 1)
    a.frame % 120 == 0 && AI.stuck_check!(br, w, 1)
    AI.control!(br, w, 1)
    mx = pl.inMX[1]; my = pl.inMY[1]; l = hypot(mx, my)
    l > 1e-9 && (inp.moveX = mx / l; inp.moveY = my / l)
    sx, sy = Render.world_to_screen(app.cam, pl.x[1], pl.y[1])
    inp.mouseX = sx + 200 * cos(pl.inAim[1]); inp.mouseY = sy + 200 * sin(pl.inAim[1])
    if pl.inAttack[1]
        a.fireOn = !a.fireOn                      # semi-auto guns need a fresh press per shot
        inp.fire = a.fireOn
    end
    pl.inInteract[1] && (inp.interact = true)
    pl.inSlot[1] != 0 && (inp.slot = pl.inSlot[1])
    pl.inInteract[1] = false; pl.inSlot[1] = 0; pl.inReload[1] = false
    if g != 0 && a.fired && !a.reloaded && pl.reloadEnd[1] == 0 && pl.mag[s, 1] < app.data.guns[g].capacity &&
       pl.ammo[app.data.guns[g].ammo, 1] > 0
        inp.reload = true
    end
end

function finish!(a::Autoplay, app::App, why)
    a.finished && return
    a.finished = true
    w = world(app)
    checks = [("player moved", a.moved), ("gun picked up", a.pickedGun), ("ammo picked up", a.pickedAmmo),
              ("shots fired", a.fired), ("magazine decreased", a.ammoDecreased), ("reload happened", a.reloaded),
              ("bot damaged by player", a.damagedBot)]
    ok = all(c -> c[2], checks)
    lines = String["AUTOPLAY result: " * (ok ? "PASS" : "FAIL") * " (" * why * ")"]
    for (n, v) in checks; push!(lines, @sprintf("  %-24s %s", n, v ? "yes" : "NO")); end
    append!(lines, a.log)
    mkpath(OPTS.outDir)
    open(joinpath(OPTS.outDir, "autoplay.txt"), "w") do io; foreach(l -> println(io, l), lines); end
    foreach(println, lines[1:8])
    OPTS.perfSecs > 0 && app.perf.measuring && perf_report(app)
    JulGame.MAIN.close = true
end

"""Scripted input for this frame (called before the frame's update)."""
function drive!(a::Autoplay, app::App, dt)
    inp = app.inp
    Input.clear_edges!(inp)
    a.finished && return
    if app.state == ST_TITLE
        inp.moveX = 0; inp.moveY = 0; inp.fire = false
        (app.t > 1.5 && (!OPTS.shots || a.shot > SHOT_TITLE)) && (inp.enter = true)
        return
    end
    if app.state == ST_PLAY
        play_step!(a, app)
        if OPTS.perfSecs > 0
            p = app.perf
            !p.measuring && a.playT >= 0 && app.t - a.playT > 3 && (perf_start!(app); logp(a, app, "perf measurement started"))
            p.measuring && app.t - p.t0 >= OPTS.perfSecs && finish!(a, app, "perf window complete")
        elseif !OPTS.shots && all_checks(a)
            finish!(a, app, "all checks met")
        end
        a.playT >= 0 && app.t - a.playT > AP_TIMEOUT && !all_checks(a) && finish!(a, app, "timeout")
    end
    OPTS.shots && shots_step!(a, app)
end

function inside_spot(app::App)
    w = world(app); pl = w.pl; R = w.data.playerRadius
    best = Inf; bx = 0.0; by = 0.0
    for c in app.r.ms.ceilings
        (c.x1 - c.x0) * (c.y1 - c.y0) < 900 && continue       # a house, not a shed or monument
        cx = (c.x0 + c.x1) / 2; cy = (c.y0 + c.y1) / 2
        d = hypot(cx - pl.x[1], cy - pl.y[1])
        d >= best && continue
        for fx in 0.3:0.1:0.7, fy in 0.3:0.1:0.7
            x = c.x0 + fx * (c.x1 - c.x0); y = c.y0 + fy * (c.y1 - c.y0)
            if !Sim.overlaps(w, x, y, R + 0.5)
                best = d; bx = x; by = y
                break
            end
        end
    end
    bx, by
end

function shots_step!(a::Autoplay, app::App)
    w = world(app); pl = w.pl
    if a.shot == SHOT_PLAY && app.state == ST_PLAY && all_checks(a) && a.shotT == 0
        a.shotT = app.t + 20.0                       # last resort if no shot lines up
    end
    if a.shot == SHOT_FACES && a.shotT == 0
        # gather the five nearest bots on open ground around the player for a crowded frame
        a.phase = AP_HOLD
        n = 0; R = w.data.playerRadius
        for step in 0:23
            n >= 5 && break
            ang = 2π * step / 24; rad = 10.0 + 6 * (step % 2)
            x = pl.x[1] + rad * cos(ang); y = pl.y[1] + rad * sin(ang)
            (Sim.overlaps(w, x, y, R + 0.5) || under_canopy(w, x, y)) && continue
            j = 0; best = Inf
            for k in 2:w.n
                (pl.alive[k] && hypot(pl.x[k] - pl.x[1], pl.y[k] - pl.y[1]) > 17) || continue
                d = hypot(pl.x[k] - pl.x[1], pl.y[k] - pl.y[1]); d < best && ((best, j) = (d, k))
            end
            j == 0 && break
            pl.x[j] = x; pl.y[j] = y; n += 1
        end
        a.shotT = app.t + 0.25
        logp(a, app, "placed $n bots around the player for fight.png")
    end
    if a.shot == SHOT_INSIDE && a.shotT == 0
        x, y = inside_spot(app)
        pl.x[1] = x; pl.y[1] = y
        a.phase = AP_HOLD                            # stand still inside
        a.shotT = app.t + 1.0
        logp(a, app, @sprintf("teleported inside a building at (%.0f, %.0f)", x, y))
    end
    if a.shot == SHOT_INSIDE
        app.inp.moveX = 0; app.inp.moveY = 0; app.inp.fire = false
    end
    if a.shot == SHOT_DEAD && a.shotT == 0
        j = nearest_bot(w)
        Sim.damage!(w, 1, 1000.0, j, active_gun(pl, j))
        a.shotT = app.t + 1.2
        logp(a, app, "player killed for the death screen")
    end
    if a.shot == SHOT_WON
        if app.state == ST_DEAD
            app.inp.enter = true
        elseif app.state == ST_PLAY && a.shotT == 0 && app.t - a.playT > 0
            a.shotT = -1
        elseif app.state == ST_PLAY && a.shotT == -1
            for j in 2:w.n
                pl.alive[j] && Sim.damage!(w, j, 1000.0, 1, 0)
            end
            a.shotT = app.t + 1.2
            logp(a, app, "all bots killed for the victory screen")
        end
    end
end

function bots_in_view(app::App)
    w = world(app); pl = w.pl; n = 0
    for j in 2:w.n
        pl.alive[j] || continue
        sx, sy = Render.world_to_screen(app.cam, pl.x[j], pl.y[j])
        (0 < sx < app.r.outW && 0 < sy < app.r.outH) && (n += 1)
    end
    n
end

"""Whether a tree or bush canopy is drawn over (x, y)."""
function under_canopy(w::World, x, y)
    for o in eachindex(w.obsAlive)
        (w.obsAlive[o] && w.obsInfo[o] != 0) || continue
        mat = w.data.obstacleInfos[w.obsInfo[o]].material
        (mat == "tree" || mat == "bush") || continue
        hypot(w.obsX[o] - x, w.obsY[o] - y) < 14 && return true
    end
    false
end

"""Screenshots are read back after the frame is drawn and before JulGame presents it."""
function after_draw!(a::Autoplay, app::App)
    OPTS.shots || return
    a.finished && return
    w = world(app); pl = w.pl
    save(name) = (Render.save_png(app.ren, joinpath(OPTS.outDir, name)); logp(a, app, "screenshot " * name); app.perf.skipNext = true)
    if a.shot == SHOT_TITLE && app.state == ST_TITLE && app.t > 1.2
        save("title.png"); a.shot = SHOT_PLAY
    elseif a.shot == SHOT_PLAY && app.state == ST_PLAY
        j = app.match.brains.target[1]
        lined = all_checks(a) && j != 0 && pl.alive[j] && w.nb > 0 &&
                hypot(pl.x[j] - pl.x[1], pl.y[j] - pl.y[1]) < 40 && !under_canopy(w, pl.x[1], pl.y[1]) &&
                !under_canopy(w, pl.x[j], pl.y[j])
        if lined || (a.shotT > 0 && app.t > a.shotT)
            save("gameplay.png"); a.shot = SHOT_FACES; a.shotT = 0
        end
    elseif a.shot == SHOT_FACES && a.shotT > 0 && app.t > a.shotT
        if bots_in_view(app) >= 3
            save("fight.png"); a.shot = SHOT_INSIDE; a.shotT = 0; a.phase = AP_BRAIN
        else
            a.shotT = 0
        end
    elseif a.shot == SHOT_INSIDE && a.shotT > 0 && app.t > a.shotT
        save("inside.png"); a.shot = SHOT_DEAD; a.shotT = 0
    elseif a.shot == SHOT_DEAD && app.state == ST_DEAD && a.shotT > 0 && app.t > a.shotT
        save("dead.png"); a.shot = SHOT_WON; a.shotT = 0; a.playT = -1
    elseif a.shot == SHOT_WON && app.state == ST_WON && a.shotT > 0 && app.t > a.shotT
        save("won.png"); a.shot = SHOT_DONE
        finish!(a, app, "screenshots complete")
    end
end

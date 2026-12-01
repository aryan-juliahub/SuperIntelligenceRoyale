module GameApp

import JulGame
using JulGame: SDL2
using Printf, Random
using ..SuperIntelligenceRoyale: Match, new_match, step!, ASSETS, DATA_DIR, ROOT, map_files
using ..Data, ..Sim, ..AI, ..Render, ..Audio, ..Input, ..UI
using ..Sim: World, SLOT_FISTS, active_gun

export run_game

const ST_TITLE = 1
const ST_PLAY = 2
const ST_DEAD = 3
const ST_WON = 4
const ST_LOADING = 5

const TICK_S = Sim.DT / 1000
const MAX_CATCHUP = 4
const NPLAYERS = 80

Base.@kwdef mutable struct Options
    autoplay::Bool = false
    shots::Bool = false
    perfSecs::Float64 = 0.0
    seed::Int = 0
    map::Int = 0
    vsync::Bool = true
    mute::Bool = false
    width::Int = 1280
    height::Int = 720
    outDir::String = joinpath(ROOT, "results")
end
const OPTS = Options()

mutable struct Perf
    measuring::Bool
    t0::Float64
    frameMs::Vector{Float64}; workMs::Vector{Float64}; tickMs::Vector{Float64}
    frameBytes::Vector{Int64}; frameGcMs::Vector{Float64}
    late::Int; dropped::Int; maxBehind::Float64
    bytesLast::Int64; gcLast::Int64; gcCount0::Int64
    skipNext::Bool
end
Perf() = Perf(false, 0, Float64[], Float64[], Float64[], Int64[], Float64[], 0, 0, 0, 0, 0, 0, false)

"""Scripted player for the playtest: a bot brain decides, and its decisions reach the game only as keyboard/mouse input."""
mutable struct Autoplay
    phase::Int
    phaseT::Float64
    startX::Float64; startY::Float64
    moved::Bool; pickedGun::Bool; pickedAmmo::Bool; fired::Bool; ammoDecreased::Bool; reloaded::Bool; damagedBot::Bool
    lastMag::Int; lastSlot::Int; lastGun::Int
    frame::Int
    fireOn::Bool
    shot::Int; shotT::Float64
    finished::Bool
    playT::Float64
    stats::String
    log::Vector{String}
end

mutable struct App
    ren::Ptr{SDL2.SDL_Renderer}
    data::GameData
    match::Match
    r::Renderer
    ui::UIState
    snd::Sounds
    inp::InputState
    state::Int
    t::Float64
    freq::Float64
    last::UInt64
    acc::Float64
    spectate::Int
    evCursor::Int
    matchNo::Int
    fresh::Bool
    cam::Render.Camera
    titleX::Float64; titleY::Float64; titleA::Float64
    pickup::Int
    perf::Perf
    auto::Union{Nothing,Autoplay}
end

include("Autoplay.jl")

world(app::App) = app.match.world

function pick_seed()
    OPTS.seed != 0 ? OPTS.seed : rand(1:10^6)
end

function init_app(ren::Ptr{SDL2.SDL_Renderer})
    vs = OPTS.vsync ? SDL2.SDL_RenderSetVSync(ren, 1) : -1    # JulGame's own vsync flag is a no-op on Metal
    t = SDL2.SDL_GetTicks()                            # replace JulGame's SDL2_gfx limiter; vsync paces frames
    JulGame.MAIN.windowManager.fpsManager[] = SDL2.LibSDL2.FPSmanager(UInt32(0), Cfloat(0), t, t, UInt32(1000))
    SDL2.SDL_SetRenderDrawBlendMode(ren, SDL2.SDL_BLENDMODE_BLEND)
    data = Data.load_data(DATA_DIR)
    nmaps = length(map_files())
    mapIndex = OPTS.map != 0 ? OPTS.map : rand(1:nmaps)
    m = new_match(data; mapIndex = mapIndex, seed = pick_seed(), nplayers = NPLAYERS)
    r = Render.load_renderer(ren, ASSETS, data, NPLAYERS)
    Render.set_world!(r, m.world, m.seed)
    ui = UI.load_ui(ren, ASSETS, NPLAYERS, r.outH)
    UI.set_names!(ui, r.face, r.skinLabels)
    snd = Audio.load_sounds(ASSETS, data)
    snd.muted = OPTS.mute
    inp = InputState()
    app = App(ren, data, m, r, ui, snd, inp, ST_TITLE, 0.0, Float64(SDL2.SDL_GetPerformanceFrequency()), 0, 0.0,
              0, 0, 1, true, Render.follow_camera(r, m.world.width / 2, m.world.height / 2),
              m.world.width / 2, m.world.height / 2, 0.0, 0, Perf(), nothing)
    OPTS.autoplay && (app.auto = Autoplay(); inp.scripted = true)
    warmup!(app)
    Audio.start_music!(snd)
    GC.gc()
    nsnd = count(c -> c != C_NULL, snd.gunFire) + count(c -> c != C_NULL, snd.gunReload)
    println("SuperIntelligenceRoyale ready: map ", mapIndex, " of ", nmaps, ", ", NPLAYERS, " players, output ", r.outW, "x", r.outH,
            ", vsync ", vs == 0 ? "on" : "off", ", audio ", snd.ok ? "on ($nsnd gun sounds)" : "off")
    app
end

"""Run every per-frame path once (armed fight, events, HUD, end cards) so nothing compiles mid-match, then reset the world."""
function warmup!(app::App)
    w = world(app); data = app.data; pl = w.pl
    muted = app.snd.muted; app.snd.muted = true
    ak = data.gunIndex["ak47"]
    for i in 1:w.n
        pl.gun[1, i] = ak; pl.active[i] = 1; pl.ammo[data.guns[ak].ammo, i] = 300
    end
    for _ in 1:160
        apply_input!(app)
        step!(app.match)
    end
    read_events!(app)
    Audio.play_events!(app.snd, w, pl.x[1], pl.y[1])
    app.cam = Render.follow_camera(app.r, pl.x[1], pl.y[1])
    Render.update_ceilings!(app.r.ms, pl.x[1], pl.y[1], 0.016)
    Render.draw_world!(app.r, w, app.cam)
    k = findfirst(w.loot.alive)
    UI.draw_hud!(app.ui, app.r, w, 1, k === nothing ? 0 : k)
    UI.draw_end!(app.ui, app.r, w, false, 2)
    UI.draw_end!(app.ui, app.r, w, true, 0)
    UI.draw_title!(app.ui, app.r, 0.0)
    Sim.reset!(w, app.match.seed)
    AI.reset_brains!(app.match.brains, w)
    fill!(app.ui.feedTime, -1e9)
    app.snd.muted = muted
    Audio.sync!(app.snd, w)
    app.evCursor = w.events.head[]
    SDL2.SDL_RenderClear(app.ren)
end

"""Start playing: the preloaded world if untouched, otherwise the next map with a new seed."""
function start_match!(app::App)
    if !app.fresh
        app.matchNo += 1
        nmaps = length(map_files())
        m = new_match(app.data; mapIndex = mod1(app.match.mapIndex + 1, nmaps), seed = pick_seed(), nplayers = NPLAYERS)
        app.match = m
        Render.set_world!(app.r, m.world, m.seed)
        UI.set_names!(app.ui, app.r.face, app.r.skinLabels)
    end
    app.fresh = false
    w = world(app)
    app.evCursor = w.events.head[]
    Audio.sync!(app.snd, w)
    fill!(app.ui.feedTime, -1e9)
    app.state = ST_PLAY; app.acc = 0; app.spectate = 0
    Audio.stop_music!(app.snd)
    GC.gc()
    app.last = SDL2.SDL_GetPerformanceCounter()
    app.perf.skipNext = true
end

function to_title!(app::App)
    app.state = ST_TITLE
    Audio.start_music!(app.snd)
end

"""Feed this frame's keyboard and mouse into the human's intents."""
function apply_input!(app::App)
    w = world(app); pl = w.pl; inp = app.inp
    pl.alive[1] || return
    pl.inMX[1] = inp.moveX; pl.inMY[1] = inp.moveY
    sx, sy = Render.world_to_screen(app.cam, pl.x[1], pl.y[1])
    (inp.mouseX != sx || inp.mouseY != sy) && (pl.inAim[1] = atan(inp.mouseY - sy, inp.mouseX - sx))
    pl.inAttack[1] = inp.fire
    inp.reload && (pl.inReload[1] = true)
    inp.interact && (pl.inInteract[1] = true)
    inp.slot != 0 && (pl.inSlot[1] = inp.slot)
    if inp.swap
        o = pl.active[1] == 1 ? Int8(2) : Int8(1)
        pl.inSlot[1] = o
    end
end

function next_alive(w::World, after::Int)
    for k in 1:w.n
        j = mod1(after + k, w.n)
        w.pl.alive[j] && return j
    end
    0
end

"""Kill feed entries from sim events since the last frame."""
function read_events!(app::App)
    w = world(app); ev = w.events
    h = ev.head[]
    app.evCursor = max(app.evCursor, h - Sim.EVENT_CAP)
    while app.evCursor < h
        app.evCursor += 1
        k = Sim.evslot(app.evCursor)
        @inbounds if ev.kind[k] == Sim.EV_KILL
            UI.record_kill!(app.ui, ev.a[k], ev.b[k], ev.c[k], w.now)
        end
        app.auto === nothing || observe!(app.auto, app, k)
    end
end

function run_ticks!(app::App, dt::Float64)
    w = world(app); p = app.perf
    app.acc += dt
    n = 0
    while app.acc >= TICK_S
        if w.over
            app.acc = 0; break
        end
        if n >= MAX_CATCHUP
            d = floor(Int, app.acc / TICK_S)
            p.measuring && !p.skipNext && (p.dropped += d)
            app.acc -= d * TICK_S
            break
        end
        if p.measuring && !p.skipNext
            p.maxBehind = max(p.maxBehind, app.acc)
            app.acc >= 2TICK_S && (p.late += 1)
        end
        t0 = SDL2.SDL_GetPerformanceCounter()
        step!(app.match)
        p.measuring && push!(p.tickMs, (SDL2.SDL_GetPerformanceCounter() - t0) / app.freq * 1000)
        app.acc -= TICK_S; n += 1
    end
end

function update_play!(app::App, dt::Float64)
    w = world(app); pl = w.pl; inp = app.inp
    app.state == ST_PLAY && apply_input!(app)
    run_ticks!(app, dt)
    read_events!(app)
    if app.state == ST_PLAY && !pl.alive[1]
        app.state = ST_DEAD
        k = pl.killer[1]
        app.spectate = (k != 0 && pl.alive[k]) ? k : next_alive(w, 1)
    elseif app.state == ST_PLAY && w.over && w.winner == 1
        app.state = ST_WON
    end
    if app.state == ST_DEAD
        (app.spectate == 0 || !pl.alive[app.spectate]) && (app.spectate = next_alive(w, app.spectate))
        inp.space && (app.spectate = next_alive(w, app.spectate))
    end
    if app.state != ST_PLAY
        inp.enter && return start_match!(app)
        inp.escape && return to_title!(app)
    elseif inp.escape
        return to_title!(app)
    end
    viewer = app.state == ST_DEAD ? app.spectate : 1
    vx = viewer == 0 ? pl.x[1] : pl.x[viewer]; vy = viewer == 0 ? pl.y[1] : pl.y[viewer]
    app.cam = Render.follow_camera(app.r, vx, vy)
    Render.update_ceilings!(app.r.ms, vx, vy, dt)
    Audio.play_events!(app.snd, w, vx, vy)
    app.pickup = app.state == ST_PLAY ? Sim.pickup_candidate(w, pl.x[1], pl.y[1]) : 0
    Render.draw_world!(app.r, w, app.cam)
    UI.draw_hud!(app.ui, app.r, w, app.state == ST_PLAY || app.state == ST_WON ? 1 : viewer, app.pickup)
    app.state == ST_DEAD && UI.draw_end!(app.ui, app.r, w, false, app.spectate)
    app.state == ST_WON && UI.draw_end!(app.ui, app.r, w, true, 0)
    nothing
end

function update_title!(app::App, dt::Float64)
    w = world(app); inp = app.inp
    app.titleA += dt * 0.05
    app.titleX = w.width / 2 + 0.3 * w.width * cos(app.titleA)
    app.titleY = w.height / 2 + 0.3 * w.height * sin(app.titleA * 1.3)
    app.cam = Render.follow_camera(app.r, app.titleX, app.titleY; zoom = 110f0)
    Render.update_ceilings!(app.r.ms, -1.0, -1.0, dt)
    Render.draw_world!(app.r, w, app.cam)
    UI.draw_title!(app.ui, app.r, app.t)
    if inp.enter || inp.click
        start_match!(app)
    elseif inp.escape
        JulGame.MAIN.close = true
    end
end

function frame!(app::App)
    now = SDL2.SDL_GetPerformanceCounter()
    dt = app.last == 0 ? 0.0 : min((now - app.last) / app.freq, 0.25)
    app.last = now
    app.t += dt
    perf_frame_begin!(app, dt)
    Input.poll!(app.inp, app.ren)
    app.auto === nothing || drive!(app.auto, app, dt)
    app.inp.mute && (app.snd.muted = !app.snd.muted; app.snd.muted && SDL2.Mix_HaltChannel(-1))
    w0 = SDL2.SDL_GetPerformanceCounter()
    if app.state == ST_TITLE
        update_title!(app, dt)
    else
        update_play!(app, dt)
    end
    p = app.perf
    p.measuring && !p.skipNext && push!(p.workMs, (SDL2.SDL_GetPerformanceCounter() - w0) / app.freq * 1000)
    app.auto === nothing || after_draw!(app.auto, app)
    nothing
end

# ------------------------------------------------------------------ perf

function perf_frame_begin!(app::App, dt)
    p = app.perf
    if p.skipNext
        p.skipNext = false
        p.bytesLast = Base.gc_bytes(); p.gcLast = Base.gc_num().total_time
        return
    end
    p.measuring || return
    push!(p.frameMs, dt * 1000)
    b = Base.gc_bytes(); push!(p.frameBytes, b - p.bytesLast); p.bytesLast = b
    gt = Base.gc_num().total_time; push!(p.frameGcMs, (gt - p.gcLast) / 1e6); p.gcLast = gt
end

function perf_start!(app::App)
    p = app.perf
    GC.gc()
    sizehint!(p.frameMs, 20000); sizehint!(p.workMs, 20000); sizehint!(p.tickMs, 5000)
    sizehint!(p.frameBytes, 20000); sizehint!(p.frameGcMs, 20000)
    p.measuring = true; p.t0 = app.t; p.skipNext = true
    p.gcCount0 = Base.gc_num().pause
end

pct(v, q) = isempty(v) ? NaN : (s = sort(v); s[clamp(ceil(Int, q * length(s)), 1, length(s))])

function perf_report(app::App)
    p = app.perf; el = app.t - p.t0; w = world(app)
    fr = p.frameMs; tk = p.tickMs
    lines = [
        @sprintf("PERF measured %.1fs frames=%d fps=%.1f vsync=%s", el, length(fr), length(fr) / el, OPTS.vsync),
        @sprintf("PERF frame interval ms: p50=%.2f p99=%.2f max=%.2f", pct(fr, 0.5), pct(fr, 0.99), maximum(fr)),
        @sprintf("PERF frame work ms (sim+draw submit): p50=%.3f p99=%.3f max=%.3f", pct(p.workMs, 0.5), pct(p.workMs, 0.99), maximum(p.workMs)),
        @sprintf("PERF tick ms: n=%d (expected %.0f) p50=%.4f p99=%.4f max=%.4f", length(tk), el * 40, pct(tk, 0.5), pct(tk, 0.99), maximum(tk)),
        @sprintf("PERF missed ticks: late(>=1 period behind)=%d dropped=%d max behind=%.1fms", p.late, p.dropped, p.maxBehind * 1000),
        @sprintf("PERF alloc: mean %.0f B/frame, max %d B/frame; GC: %d pauses, %.2f ms total, max in one frame %.2f ms",
                 sum(p.frameBytes) / max(1, length(p.frameBytes)), maximum(p.frameBytes; init = 0), Base.gc_num().pause - p.gcCount0,
                 sum(p.frameGcMs), maximum(p.frameGcMs; init = 0.0)),
        @sprintf("PERF game: tick=%d alive=%d bullets=%d shots=%d hits=%d loot=%d", w.tick, w.alive, w.nb, w.shots, w.hits, count(w.loot.alive)),
    ]
    mkpath(OPTS.outDir)
    open(joinpath(OPTS.outDir, "perf.txt"), "w") do io; foreach(l -> println(io, l), lines); end
    foreach(println, lines)
end

# ------------------------------------------------------------------ entry

function parse_args!(args)
    k = 1
    while k <= length(args)
        a = args[k]
        if a == "--autoplay"; OPTS.autoplay = true
        elseif a == "--shots"; OPTS.shots = true
        elseif a == "--perf"; OPTS.perfSecs = parse(Float64, args[k+1]); k += 1
        elseif a == "--seed"; OPTS.seed = parse(Int, args[k+1]); k += 1
        elseif a == "--map"; OPTS.map = parse(Int, args[k+1]); k += 1
        elseif a == "--no-vsync"; OPTS.vsync = false
        elseif a == "--mute"; OPTS.mute = true
        elseif a == "--size"; OPTS.width, OPTS.height = parse.(Int, split(args[k+1], "x")); k += 1
        else error("unknown argument $a (see run.jl)")
        end
        k += 1
    end
end

"""Open the window and run until it is closed."""
function run_game(args = ARGS)
    parse_args!(args)
    game = joinpath(ROOT, "game")
    mkpath(joinpath(game, "src"))
    cd(joinpath(game, "src"))
    cfg = Dict("WindowName" => "SuperIntelligenceRoyale", "Width" => string(OPTS.width), "Height" => string(OPTS.height),
               "FrameRate" => "120", "Vsync" => OPTS.vsync ? "1" : "0", "Fullscreen" => "0")
    JulGame.SceneBuilderModule.load_and_prepare_scene(JulGame.SceneBuilderModule.Scene("game.json", game), JulGame.MainLoop();
                                                     config = cfg, windowName = "SuperIntelligenceRoyale")
    nothing
end

end

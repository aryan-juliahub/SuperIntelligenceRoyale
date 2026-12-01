module Render

using JSON3, Random
using JulGame: SDL2
using ..Data
using ..Sim
using ..Sim: World, SLOT_FISTS, active_gun

export Renderer, Camera, load_renderer, set_world!, draw_world!, follow_camera

const PIXI_SCALE = 20f0
const DEFAULT_ZOOM = 70f0        # suroi's 1x scope
# Suroi skins used when assets/skins/ has no custom <name>_base.png/<name>_fist.png pairs; index 1 is the human's skin.
const DEFAULT_SKINS = ("sunny", "sky", "mango", "blueberry_smoothie", "bubblegum", "aurora", "nebula", "floral", "spearmint")
const HUMAN_RING = (0xff, 0xd8, 0x40, 0xff)
const GAS_SEGMENTS = 96
const MINIMAP_PX = 512

include("atlas.jl")
include("map.jl")

mutable struct Renderer
    ren::Ptr{SDL2.SDL_Renderer}
    atlas::Atlas
    ms::MapScene
    skinBase::Vector{Int32}; skinFist::Vector{Int32}
    face::Vector{Int8}           # index into the skin set per player
    faceBase::Vector{Int32}; faceFist::Vector{Int32}
    skinLabels::Vector{String}   # kill-feed name per skin in the set; empty means "Bot"
    gunWorld::Vector{Int32}; gunIcon::Vector{Int32}; gunBg::Vector{Int32}
    ammoIcon::Vector{Int32}
    trail::Int32; muzzle::Int32; blood::Int32
    gasVerts::Vector{SDL2.SDL_Vertex}
    gasIdx::Vector{Cint}
    ring::Vector{SDL2.SDL_FPoint}
    minimap::Ptr{SDL2.SDL_Texture}
    outW::Int; outH::Int
end

function load_renderer(ren, assets::String, data::GameData, nplayers::Int)
    w, h = Ref{Cint}(0), Ref{Cint}(0); SDL2.SDL_GetRendererOutputSize(ren, w, h)
    atlas = load_atlas(ren, joinpath(assets, "spritesheets"), "normal@1x")
    skindir = joinpath(assets, "skins")
    custom = isdir(skindir) ? sort!([f[1:end-9] for f in readdir(skindir) if endswith(f, "_base.png") &&
                                     isfile(joinpath(skindir, f[1:end-9] * "_fist.png"))]) : String[]
    if !isempty(custom)
        for f in custom, part in ("_base", "_fist")
            register_image!(atlas, ren, joinpath(skindir, f * part * ".png"), f * part)
        end
        set, labels = custom, String[uppercasefirst(f) for f in custom]
    else
        set, labels = DEFAULT_SKINS, String[]
    end
    fb = Int32[frame_id(atlas, f * "_base") for f in set]
    ff = Int32[frame_id(atlas, f * "_fist") for f in set]
    face = ones(Int8, nplayers)
    gw = Int32[frame_id(atlas, g.id * "_world") for g in data.guns]
    gi = Int32[frame_id(atlas, g.id) for g in data.guns]
    gb = Int32[g.ammo == 0 ? Int32(0) : frame_id(atlas, "loot_background_gun_" * data.ammos[g.ammo].id) for g in data.guns]
    ai = Int32[frame_id(atlas, a.id) for a in data.ammos]
    n = GAS_SEGMENTS
    idx = Cint[]
    for k in 0:n-1
        a = 2k; b = 2k + 1; c = 2((k + 1) % n); d = 2((k + 1) % n) + 1
        append!(idx, (a, b, c, c, b, d))
    end
    empty = MapScene(0, 0, DrawCmd[], (0, 0, 0), NTuple{2,Float32}[], NTuple{4,UInt8}[], SDL2.SDL_Vertex[],
                     Vector{SDL2.SDL_Vertex}(undef, 4), 32f0, COLORS.border, CeilBox[], Float32[], Float32[])
    Renderer(ren, atlas, empty, Int32[fb[f] for f in face], Int32[ff[f] for f in face], face, fb, ff, labels, gw, gi, gb, ai, frame_id(atlas, "base_trail"), frame_id(atlas, "muzzle_flash"),
             frame_id(atlas, "blood_decal"), Vector{SDL2.SDL_Vertex}(undef, 2n), idx,
             Vector{SDL2.SDL_FPoint}(undef, 129), C_NULL, w[], h[])
end

"""Skins for a match: the human gets the first skin in the set, bots a random one from `seed`."""
function assign_faces!(r::Renderer, seed)
    rng = Random.Xoshiro(seed)
    for i in eachindex(r.face)
        f = i == 1 ? Int8(1) : Int8(rand(rng, eachindex(r.faceBase)))
        r.face[i] = f; r.skinBase[i] = r.faceBase[f]; r.skinFist[i] = r.faceFist[f]
    end
end

"""Rebuild the map draw list and minimap for a newly loaded world."""
function set_world!(r::Renderer, w::World, seed = 1)
    assign_faces!(r, seed)
    r.ms = build_map(r.atlas, w)
    build_minimap!(r, w)
    r
end

"""Camera centred on world unit (x, y) with suroi's zoom rule: half the larger screen side spans `zoom` units."""
function follow_camera(r::Renderer, x, y; zoom = DEFAULT_ZOOM)
    s = Float32(max(r.outW, r.outH)) * 0.5f0 / (zoom * PIXI_SCALE)
    Camera(Float32(x) * PIXI_SCALE, Float32(y) * PIXI_SCALE, s, r.outW / 2f0, r.outH / 2f0)
end

# ------------------------------------------------------------------ minimap

function build_minimap!(r::Renderer, w::World)
    ren = r.ren
    r.minimap != C_NULL && SDL2.SDL_DestroyTexture(r.minimap)
    tex = SDL2.SDL_CreateTexture(ren, SDL2.SDL_PIXELFORMAT_ARGB8888, SDL2.SDL_TEXTUREACCESS_TARGET, MINIMAP_PX, MINIMAP_PX)
    SDL2.SDL_SetTextureBlendMode(tex, SDL2.SDL_BLENDMODE_BLEND)
    SDL2.SDL_SetRenderTarget(ren, tex)
    ms = r.ms
    b = ms.border
    SDL2.SDL_SetRenderDrawColor(ren, b[1], b[2], b[3], 0xff)
    SDL2.SDL_RenderClear(ren)
    k = Float32(MINIMAP_PX) / (ms.width * PIXI_SCALE)
    cam = Camera(ms.width * PIXI_SCALE / 2, ms.height * PIXI_SCALE / 2, k, MINIMAP_PX / 2f0, MINIMAP_PX / 2f0)
    draw_terrain(ren, ms, cam)
    SDL2.SDL_SetRenderDrawColor(ren, 0x5a, 0x4a, 0x3a, 0xff)
    for c in ms.ceilings
        x0, y0 = world_to_screen(cam, c.x0, c.y0); x1, y1 = world_to_screen(cam, c.x1, c.y1)
        SDL2.SDL_RenderFillRectF(ren, Ref(SDL2.SDL_FRect(x0, y0, x1 - x0, y1 - y0)))
    end
    SDL2.SDL_SetRenderTarget(ren, C_NULL)
    r.minimap = tex
end

"""Minimap at screen rect (x, y, size): terrain, both gas circles, and the viewer."""
function draw_minimap(r::Renderer, w::World, x::Float32, y::Float32, size::Float32, viewer::Int)
    ren = r.ren
    SDL2.SDL_SetRenderDrawColor(ren, 0, 0, 0, 140)
    SDL2.SDL_RenderFillRectF(ren, Ref(SDL2.SDL_FRect(x - 3, y - 3, size + 6, size + 6)))
    SDL2.SDL_RenderCopyF(ren, r.minimap, C_NULL, Ref(SDL2.SDL_FRect(x, y, size, size)))
    k = size / Float32(w.width)
    gs = w.gas
    ring_screen(r, x + Float32(gs.curX) * k, y + Float32(gs.curY) * k, Float32(gs.curR) * k, (0xff, 0x60, 0x20, 0xff))
    gs.state != 0 && ring_screen(r, x + Float32(gs.newX) * k, y + Float32(gs.newY) * k, Float32(gs.newR) * k, (0xff, 0xff, 0xff, 0xff))
    if viewer != 0
        px = x + Float32(w.pl.x[viewer]) * k; py = y + Float32(w.pl.y[viewer]) * k
        SDL2.SDL_SetRenderDrawColor(ren, 0xff, 0xff, 0x40, 0xff)
        SDL2.SDL_RenderFillRectF(ren, Ref(SDL2.SDL_FRect(px - 3, py - 3, 6, 6)))
    end
end

function ring_screen(r::Renderer, cx::Float32, cy::Float32, rad::Float32, col)
    p = r.ring
    SDL2.SDL_SetRenderDrawColor(r.ren, col[1], col[2], col[3], col[4])
    @inbounds for k in 0:128
        a = 2π * k / 128
        p[k+1] = SDL2.SDL_FPoint(cx + rad * cos(a), cy + rad * sin(a))
    end
    SDL2.SDL_RenderDrawLinesF(r.ren, p, 129)
end

# ------------------------------------------------------------------ entities

function draw_loot(r::Renderer, w::World, cam::Camera)
    lp = w.loot; atlas = r.atlas; P = PIXI_SCALE
    @inbounds for k in 1:w.lootHw
        lp.alive[k] || continue
        x = Float32(lp.x[k]) * P; y = Float32(lp.y[k]) * P
        if lp.kind[k] == LOOT_GUN
            g = lp.item[k]
            bg = r.gunBg[g]; ic = r.gunIcon[g]
            bg != 0 && draw_frame(r.ren, atlas.frames[bg], cam, x, y, 0f0, 1f0, 1f0)
            ic != 0 && draw_frame(r.ren, atlas.frames[ic], cam, x, y, 0f0, 0.85f0, 0.85f0)
        else
            ic = r.ammoIcon[lp.item[k]]
            ic != 0 && draw_frame(r.ren, atlas.frames[ic], cam, x, y, 0f0, 1f0, 1f0)
        end
    end
end

function draw_bullets(r::Renderer, w::World, cam::Camera)
    bl = w.bl; P = PIXI_SCALE
    r.trail == 0 && return
    f = r.atlas.frames[r.trail]
    SDL2.SDL_SetTextureAlphaMod(f.tex, 0xd0)
    @inbounds for k in 1:w.nb
        trav = hypot(bl.x[k] - bl.ox[k], bl.y[k] - bl.oy[k])
        g = bl.gun[k]
        maxL = 12.0 * (g == 0 ? 1.0 : w.data.guns[g].tracerLength)
        L = Float32(min(trav, maxL)) * P
        L < 1f0 && continue
        a = Float32(atan(bl.dy[k], bl.dx[k]))
        x = Float32(bl.x[k]) * P - Float32(bl.dx[k]) * L / 2; y = Float32(bl.y[k]) * P - Float32(bl.dy[k]) * L / 2
        draw_frame(r.ren, f, cam, x, y, a, L / f.w, 0.8f0)
    end
    SDL2.SDL_SetTextureAlphaMod(f.tex, 0xff)
end

@inline function rel(x, y, c, s, lx, ly)
    (x + lx * c - ly * s, y + lx * s + ly * c)
end

"""Body, fists, gun and muzzle flash in suroi's order: fists and gun under the body unless the gun lifts the fists."""
function draw_player(r::Renderer, w::World, cam::Camera, i::Int)
    pl = w.pl; atlas = r.atlas; P = PIXI_SCALE; ren = r.ren
    x = Float32(pl.x[i]) * P; y = Float32(pl.y[i]) * P; rot = Float32(pl.rot[i])
    s, c = sincos(rot)
    ff = atlas.frames[r.skinFist[i]]
    g = active_gun(pl, i)
    hurt = w.now - pl.lastHurt[i] < 120
    body = atlas.frames[r.skinBase[i]]
    hurt && SDL2.SDL_SetTextureColorMod(body.tex, 0xff, 0x90, 0x90)
    if g == 0
        t = Float32(w.now - pl.punchAt[i])
        ext = t < 125 ? t / 125 : t < 250 ? 1 - (t - 125) / 125 : 0f0
        lx = 38f0 + 37f0 * (pl.punchLeft[i] ? ext : 0f0); ly = -35f0 + 25f0 * (pl.punchLeft[i] ? ext : 0f0)
        rx = 38f0 + 37f0 * (pl.punchLeft[i] ? 0f0 : ext); ry = 35f0 - 25f0 * (pl.punchLeft[i] ? 0f0 : ext)
        draw_frame(ren, body, cam, x, y, 0f0, 1f0, 1f0)
        a, b = rel(x, y, c, s, lx, ly); draw_frame(ren, ff, cam, a, b, rot, 1f0, 1f0)
        a, b = rel(x, y, c, s, rx, ry); draw_frame(ren, ff, cam, a, b, rot, 1f0, 1f0)
    else
        gd = w.data.guns[g]
        recoil = w.now - pl.lastShot[i] < 60 ? -6f0 : 0f0
        if !gd.fistsOnTop
            a, b = rel(x, y, c, s, gd.fistLX + recoil, gd.fistLY); draw_frame(ren, ff, cam, a, b, rot, 1f0, 1f0)
            a, b = rel(x, y, c, s, gd.fistRX + recoil, gd.fistRY); draw_frame(ren, ff, cam, a, b, rot, 1f0, 1f0)
        end
        gf = r.gunWorld[g]
        if gf != 0
            a, b = rel(x, y, c, s, gd.imageX + recoil, gd.imageY); draw_frame(ren, atlas.frames[gf], cam, a, b, rot, 1f0, 1f0)
        end
        if w.now - pl.lastShot[i] < 50 && r.muzzle != 0
            mf = atlas.frames[r.muzzle]
            L = Float32(gd.length) * P + mf.w * 0.5f0
            a, b = rel(x, y, c, s, L, 0f0); draw_frame(ren, mf, cam, a, b, rot, 1f0, 1f0)
        end
        draw_frame(ren, body, cam, x, y, 0f0, 1f0, 1f0)
        if gd.fistsOnTop
            a, b = rel(x, y, c, s, gd.fistLX + recoil, gd.fistLY); draw_frame(ren, ff, cam, a, b, rot, 1f0, 1f0)
            a, b = rel(x, y, c, s, gd.fistRX + recoil, gd.fistRY); draw_frame(ren, ff, cam, a, b, rot, 1f0, 1f0)
        end
    end
    hurt && SDL2.SDL_SetTextureColorMod(body.tex, 0xff, 0xff, 0xff)
end

function draw_players(r::Renderer, w::World, cam::Camera)
    pl = w.pl
    if r.blood != 0
        bf = r.atlas.frames[r.blood]
        @inbounds for i in 1:w.n
            (!pl.alive[i] && pl.deathTick[i] > 0) || continue
            draw_frame(r.ren, bf, cam, Float32(pl.x[i]) * PIXI_SCALE, Float32(pl.y[i]) * PIXI_SCALE, Float32(i), 1.5f0, 1.5f0)
        end
    end
    if pl.alive[1]
        sx, sy = world_to_screen(cam, pl.x[1], pl.y[1])
        rad = Float32(w.data.playerRadius) * PIXI_SCALE * cam.zoom
        for off in (1.15f0, 1.2f0, 1.25f0, 1.3f0)
            ring_screen(r, sx, sy, rad * off, HUMAN_RING)
        end
        a = sy - rad * 1.45f0
        SDL2.SDL_SetRenderDrawColor(r.ren, HUMAN_RING[1], HUMAN_RING[2], HUMAN_RING[3], 0xff)
        for k in 0:7
            SDL2.SDL_RenderDrawLineF(r.ren, sx - (8 - k), a - 10 - k, sx + (8 - k), a - 10 - k)
        end
    end
    @inbounds for i in 1:w.n
        pl.alive[i] && draw_player(r, w, cam, i)
    end
end

"""Gas: a translucent band from the safe circle out past the screen corners."""
function draw_gas(r::Renderer, w::World, cam::Camera)
    gs = w.gas
    cx = (Float32(gs.curX) * PIXI_SCALE - cam.x) * cam.zoom + cam.hw
    cy = (Float32(gs.curY) * PIXI_SCALE - cam.y) * cam.zoom + cam.hh
    rin = Float32(gs.curR) * PIXI_SCALE * cam.zoom
    rout = rin + 4f0 * (cam.hw + cam.hh) + hypot(cx - cam.hw, cy - cam.hh)
    col = SDL2.SDL_Color(GAS_COLOR[1], GAS_COLOR[2], GAS_COLOR[3], GAS_COLOR[4])
    v = r.gasVerts; n = GAS_SEGMENTS
    @inbounds for k in 0:n-1
        s, c = sincos(2π * k / n)
        v[2k+1] = SDL2.SDL_Vertex(SDL2.SDL_FPoint(cx + rin * c, cy + rin * s), col, SDL2.SDL_FPoint(0, 0))
        v[2k+2] = SDL2.SDL_Vertex(SDL2.SDL_FPoint(cx + rout * c, cy + rout * s), col, SDL2.SDL_FPoint(0, 0))
    end
    SDL2.SDL_RenderGeometry(r.ren, C_NULL, v, 2n, r.gasIdx, length(r.gasIdx))
    if gs.state != 0
        p = r.ring
        nx = (Float32(gs.newX) * PIXI_SCALE - cam.x) * cam.zoom + cam.hw
        ny = (Float32(gs.newY) * PIXI_SCALE - cam.y) * cam.zoom + cam.hh
        nr = Float32(gs.newR) * PIXI_SCALE * cam.zoom
        for off in (0f0, 1f0, 2f0)
            ring_screen(r, nx, ny, nr + off, (0xff, 0xff, 0xff, 0xc0))
        end
    end
end

"""The world as seen from `viewer`'s camera, in suroi's z order."""
function draw_world!(r::Renderer, w::World, cam::Camera)
    ren = r.ren; ms = r.ms; atlas = r.atlas
    b = ms.border
    SDL2.SDL_SetRenderDrawColor(ren, b[1], b[2], b[3], 0xff)
    SDL2.SDL_RenderClear(ren)
    draw_terrain(ren, ms, cam)
    p1, p2, p3 = ms.passEnd
    draw_cmds(ren, atlas, ms, w, cam, 1, p1)
    draw_loot(r, w, cam)
    draw_cmds(ren, atlas, ms, w, cam, p1 + 1, p2)
    draw_bullets(r, w, cam)
    draw_cmds(ren, atlas, ms, w, cam, p2 + 1, p3)
    draw_players(r, w, cam)
    draw_cmds(ren, atlas, ms, w, cam, p3 + 1, length(ms.cmds))
    draw_gas(r, w, cam)
    nothing
end

end

const Z_INDEX_COUNT = 23
const Z_BUILDINGS_FLOOR = 1
const Z_OBSTACLES_LAYER1 = 6
const Z_LOOT = 7
const Z_BULLETS = 11
const Z_PLAYERS = 13
const Z_BUILDINGS_CEILING = 17
const WALL_STROKE = 8f0
const LAYERS_SHOWN = (0, 1)   # Ground and ToFloor1, as seen by a player on the ground

"""One map sprite or wall rect. `owner` ties it to a sim obstacle (hidden or shown as `residue`
once destroyed); `bld` ties a ceiling image to its building so it can fade out."""
struct DrawCmd
    frame::Int32                 # -1 = filled rect (walls)
    x::Float32; y::Float32
    rot::Float32
    sx::Float32; sy::Float32
    tint::UInt32                 # 0xRRGGBB
    alpha::UInt8
    owner::Int32
    bld::Int32
    residue::Int32
    shrink::Float32              # scale left at zero health
end

struct CeilBox
    bld::Int32
    x0::Float64; y0::Float64; x1::Float64; y1::Float64
end

struct MapScene
    width::Float32; height::Float32
    cmds::Vector{DrawCmd}
    passEnd::NTuple{3,Int}       # last cmd below loot, below bullets, below players
    terrain_xy::Vector{NTuple{2,Float32}}   # world px, triangle list
    terrain_rgba::Vector{NTuple{4,UInt8}}
    verts::Vector{SDL2.SDL_Vertex}
    quad::Vector{SDL2.SDL_Vertex}
    grid::Float32
    border::NTuple{4,UInt8}
    ceilings::Vector{CeilBox}
    ceilAlpha::Vector{Float32}   # per map object
    ceilTarget::Vector{Float32}
end

function hsl(h, s, l)
    s /= 100; l /= 100
    c = (1 - abs(2l - 1)) * s; hp = h / 60; x = c * (1 - abs(mod(hp, 2) - 1))
    r, g, b = hp < 1 ? (c, x, 0) : hp < 2 ? (x, c, 0) : hp < 3 ? (0, c, x) : hp < 4 ? (0, x, c) : hp < 5 ? (x, 0, c) : (c, 0, x)
    m = l - c / 2
    (round(UInt8, 255(r + m)), round(UInt8, 255(g + m)), round(UInt8, 255(b + m)), 0xff)
end

const COLORS = (grass = hsl(95, 41, 38), water = hsl(211, 63, 42), border = hsl(211, 63, 30),
                beach = hsl(40, 39, 55), riverBank = hsl(34, 41, 32), trail = hsl(35, 50, 40))
const GAS_COLOR = (hsl(17, 100, 50)[1:3]..., UInt8(round(0.55 * 255)))

pt(p) = (Float32(p[1]) * PIXI_SCALE, Float32(p[2]) * PIXI_SCALE)

function add_fan!(xy, rgba, pts, c, col)
    n = length(pts)
    for i in 1:n
        push!(xy, c, pts[i], pts[mod1(i + 1, n)]); append!(rgba, (col, col, col))
    end
end

function add_ring!(xy, rgba, pts, c, col; k = 20f0)
    n = length(pts)
    far(p) = (c[1] + (p[1] - c[1]) * k, c[2] + (p[2] - c[2]) * k)
    for i in 1:n
        a = pts[i]; b = pts[mod1(i + 1, n)]
        push!(xy, a, b, far(b), a, far(b), far(a)); append!(rgba, ntuple(_ -> col, 6))
    end
end

function add_strip!(xy, rgba, pts, col)
    n = length(pts); half = n ÷ 2
    for i in 1:half-1
        l0 = pts[i]; l1 = pts[i+1]; r0 = pts[n+1-i]; r1 = pts[n-i]
        push!(xy, l0, l1, r1, l0, r1, r0); append!(rgba, ntuple(_ -> col, 6))
    end
end

"""Terrain triangles back to front: beach, grass, river banks, river water, then the ocean ring."""
function build_terrain(m)
    xy = NTuple{2,Float32}[]; rgba = NTuple{4,UInt8}[]
    c = (Float32(m.width) * PIXI_SCALE / 2, Float32(m.height) * PIXI_SCALE / 2)
    beach = [pt(p) for p in m.beach]; grass = [pt(p) for p in m.grass]
    add_fan!(xy, rgba, beach, c, COLORS.beach)
    add_fan!(xy, rgba, grass, c, COLORS.grass)
    for r in m.rivers
        add_strip!(xy, rgba, [pt(p) for p in r.bank], r.isTrail ? COLORS.trail : COLORS.riverBank)
    end
    for r in m.rivers
        r.water === nothing && continue
        add_strip!(xy, rgba, [pt(p) for p in r.water], COLORS.water)
    end
    add_ring!(xy, rgba, beach, c, COLORS.water)
    xy, rgba
end

tint_of(v) = v === nothing ? 0xffffff : UInt32(v)

function obstacle_texture(def, id)
    tex = String(something(get(get(def, :frames, Dict()), :base, nothing), def.idString))
    variations = get(def, :variations, nothing)
    variation = variations === nothing ? nothing : id % variations
    isTree = get(def, :isTree, false) === true
    trunkV = get(def, :trunkVariations, nothing); leavesV = get(def, :leavesVariations, nothing)
    if variation !== nothing && !(isTree && trunkV === nothing)
        tex *= "_" * string(isTree && leavesV !== nothing ? ceil(Int, (variation + 1) / trunkV) : variation + 1)
    end
    leaves = nothing
    fr = get(def, :frames, nothing)
    if isTree && fr !== nothing && haskey(fr, :leaves)
        leaves = String(fr.leaves) * (variation === nothing ? "" : "_" * string((leavesV !== nothing ? variation % leavesV : variation) + 1))
    end
    tex, leaves
end

function ceiling_boxes!(out, h, x, y, o, bld)
    t = Sim.hbkey(h)
    if t == "rect"
        a1, b1 = Sim.addadj(x, y, Float64(h.min.x), Float64(h.min.y), o)
        a2, b2 = Sim.addadj(x, y, Float64(h.max.x), Float64(h.max.y), o)
        push!(out, CeilBox(bld, min(a1, a2), min(b1, b2), max(a1, a2), max(b1, b2)))
    elseif t == "group"
        for c in h.hitboxes; ceiling_boxes!(out, c, x, y, o, bld); end
    elseif t == "circle"
        p = get(h, :position, nothing)
        cx, cy = Sim.addadj(x, y, p === nothing ? 0.0 : Float64(p.x), p === nothing ? 0.0 : Float64(p.y), o)
        r = Float64(h.radius)
        push!(out, CeilBox(bld, cx - r, cy - r, cx + r, cy + r))
    end
end

function build_map(atlas::Atlas, w::Sim.World)
    m = w.map; data = w.data
    keyed = Tuple{Float64,Float64,Int,DrawCmd}[]
    ceilings = CeilBox[]
    seq = 0
    function add!(name, z, subz, x, y, rot, sx, sy, tint = 0xffffff, alpha = 0xff; owner = 0, bld = 0, residue = 0, shrink = 1f0)
        id = frame_id(atlas, name)
        id == 0 && return
        seq += 1
        push!(keyed, (z, subz, seq, DrawCmd(id, x, y, rot, sx, sy, tint, alpha, owner, bld, residue, shrink)))
    end
    for (oi, o) in enumerate(m.objects)
        o.layer in LAYERS_SHOWN || continue
        zoff = (o.layer + 1) * Z_INDEX_COUNT
        x = Float32(o.x) * PIXI_SCALE; y = Float32(o.y) * PIXI_SCALE; rot = Float32(o.rotation)
        if o.kind == "obstacle"
            def = data.obstacles[o.idString]
            get(def, :invisible, false) === true && continue
            z = get(def, :zIndex, Z_OBSTACLES_LAYER1) + zoff
            s = Float32(o.scale)
            wall = get(def, :wall, nothing)
            if wall !== nothing
                hb = def.hitbox
                cxo = Float32(hb.min.x + hb.max.x) / 2 * PIXI_SCALE * s; cyo = Float32(hb.min.y + hb.max.y) / 2 * PIXI_SCALE * s
                hw = Float32(hb.max.x - hb.min.x) / 2 * PIXI_SCALE * s; hh = Float32(hb.max.y - hb.min.y) / 2 * PIXI_SCALE * s
                sr, cr = sincos(rot)
                wx = x + cxo * cr - cyo * sr; wy = y + cxo * sr + cyo * cr
                seq += 1; push!(keyed, (z, 0, seq, DrawCmd(-1, wx, wy, rot, hw, hh, UInt32(wall.borderColor), 0xff, 0, 0, 0, 1f0)))
                seq += 1; push!(keyed, (z, 0.5, seq, DrawCmd(-1, wx, wy, rot, hw - WALL_STROKE, hh - WALL_STROKE, UInt32(wall.color), 0xff, 0, 0, 0, 1f0)))
                continue
            end
            tex, leaves = obstacle_texture(def, o.id)
            tint = tint_of(get(def, :tint, nothing))
            owner = o.layer == 0 ? Int(w.objOwner[oi]) : 0
            info = owner == 0 ? 0 : w.obsInfo[owner]
            residue = info == 0 ? Int32(0) : frame_id(atlas, data.obstacleInfos[info].residue)
            shrink = info == 0 ? 1f0 : data.obstacleInfos[info].destroyScale
            add!(tex, z, 0, x, y, rot, s, s, tint; owner = owner, residue = residue, shrink = shrink)
            leaves === nothing || add!(leaves, z + 0.1, 0, x, y, rot, s, s, tint; owner = owner, shrink = shrink)
        else
            def = data.buildings[o.idString]
            sr, cr = sincos(rot)
            ch = get(def, :ceilingHitbox, nothing)
            ch === nothing || ceiling_boxes!(ceilings, ch, Float64(o.x), Float64(o.y), Int(o.orientation), Int32(oi))
            for (images, z, isCeil) in ((get(def, :floorImages, []), get(def, :floorZIndex, Z_BUILDINGS_FLOOR), false),
                                        (get(def, :ceilingImages, []), get(def, :ceilingZIndex, Z_BUILDINGS_CEILING), true))
                for im in images
                    px = Float32(im.position.x) * PIXI_SCALE; py = Float32(im.position.y) * PIXI_SCALE
                    sc = get(im, :scale, nothing)
                    sx = sc === nothing ? 1f0 : Float32(sc.x); sy = sc === nothing ? 1f0 : Float32(sc.y)
                    tint = get(im, :beachTinted, false) === true ?
                        (UInt32(COLORS.beach[1]) << 16 | UInt32(COLORS.beach[2]) << 8 | COLORS.beach[3]) :
                        tint_of(get(im, :tint, nothing))
                    alpha = round(UInt8, 255 * Float64(get(im, :alpha, 1)))
                    add!(String(im.key), z + zoff, Float64(get(im, :zIndex, 0)),
                         x + px * cr - py * sr, y + px * sr + py * cr,
                         rot + Float32(get(im, :rotation, 0)), sx, sy, tint, alpha; bld = isCeil ? oi : 0)
                end
            end
        end
    end
    sort!(keyed; by = k -> (k[1], k[2], k[3]))
    cmds = [k[4] for k in keyed]
    zs = [k[1] for k in keyed]
    g0 = Z_INDEX_COUNT
    passEnd = (searchsortedlast(zs, g0 + Z_LOOT - 0.5), searchsortedlast(zs, g0 + Z_BULLETS - 0.5), searchsortedlast(zs, g0 + Z_PLAYERS - 0.5))
    xy, rgba = build_terrain(m)
    verts = Vector{SDL2.SDL_Vertex}(undef, length(xy))
    n = length(m.objects)
    MapScene(Float32(m.width), Float32(m.height), cmds, passEnd, xy, rgba, verts, Vector{SDL2.SDL_Vertex}(undef, 4), 32f0,
             COLORS.border, ceilings, ones(Float32, n), ones(Float32, n))
end

"""Fade ceilings toward hidden for buildings whose ceiling hitbox contains (x, y)."""
function update_ceilings!(ms::MapScene, x, y, dt)
    fill!(ms.ceilTarget, 1f0)
    @inbounds for c in ms.ceilings
        (c.x0 <= x <= c.x1 && c.y0 <= y <= c.y1) && (ms.ceilTarget[c.bld] = 0f0)
    end
    k = Float32(min(1.0, dt / 0.15))
    @inbounds for c in ms.ceilings
        b = c.bld
        ms.ceilAlpha[b] += (ms.ceilTarget[b] - ms.ceilAlpha[b]) * k
    end
end

inside_building(ms::MapScene, x, y) = any(c -> c.x0 <= x <= c.x1 && c.y0 <= y <= c.y1, ms.ceilings)

function draw_terrain(ren, ms::MapScene, cam::Camera)
    v = ms.verts
    @inbounds for i in eachindex(ms.terrain_xy)
        p = ms.terrain_xy[i]; c = ms.terrain_rgba[i]
        v[i] = SDL2.SDL_Vertex(SDL2.SDL_FPoint((p[1] - cam.x) * cam.zoom + cam.hw, (p[2] - cam.y) * cam.zoom + cam.hh),
                               SDL2.SDL_Color(c[1], c[2], c[3], c[4]), SDL2.SDL_FPoint(0, 0))
    end
    SDL2.SDL_RenderGeometry(ren, C_NULL, v, length(v), C_NULL, 0)
    SDL2.SDL_SetRenderDrawBlendMode(ren, SDL2.SDL_BLENDMODE_BLEND)
    SDL2.SDL_SetRenderDrawColor(ren, 0, 0, 0, 26)
    g = ms.grid * PIXI_SCALE; lw = max(1f0, 0.3f0 * PIXI_SCALE * cam.zoom)
    W = ms.width * PIXI_SCALE; H = ms.height * PIXI_SCALE
    x0 = cam.x - cam.hw / cam.zoom; x1 = cam.x + cam.hw / cam.zoom
    y0 = cam.y - cam.hh / cam.zoom; y1 = cam.y + cam.hh / cam.zoom
    gx = max(0f0, floor(x0 / g) * g)
    while gx <= min(W, x1)
        sx = (gx - cam.x) * cam.zoom + cam.hw
        SDL2.SDL_RenderFillRectF(ren, Ref(SDL2.SDL_FRect(sx - lw / 2, (0 - cam.y) * cam.zoom + cam.hh, lw, H * cam.zoom)))
        gx += g
    end
    gy = max(0f0, floor(y0 / g) * g)
    while gy <= min(H, y1)
        sy = (gy - cam.y) * cam.zoom + cam.hh
        SDL2.SDL_RenderFillRectF(ren, Ref(SDL2.SDL_FRect((0 - cam.x) * cam.zoom + cam.hw, sy - lw / 2, W * cam.zoom, lw)))
        gy += g
    end
    nothing
end

const QUAD_IDX = Cint[0, 1, 2, 0, 2, 3]

"""Filled rect centred at `(c.x, c.y)` with half extents `(c.sx, c.sy)`, rotated `c.rot`."""
function draw_rect(ren, q::Vector{SDL2.SDL_Vertex}, cam::Camera, c::DrawCmd)
    s, co = sincos(c.rot)
    cx = (c.x - cam.x) * cam.zoom + cam.hw; cy = (c.y - cam.y) * cam.zoom + cam.hh
    r = (abs(c.sx) + abs(c.sy)) * cam.zoom
    (cx + r < 0 || cy + r < 0 || cx - r > 2cam.hw || cy - r > 2cam.hh) && return false
    col = SDL2.SDL_Color((c.tint >> 16) % UInt8, (c.tint >> 8) % UInt8, c.tint % UInt8, c.alpha)
    @inbounds for (i, (u, v)) in enumerate(((-1f0, -1f0), (1f0, -1f0), (1f0, 1f0), (-1f0, 1f0)))
        lx = u * c.sx; ly = v * c.sy
        q[i] = SDL2.SDL_Vertex(SDL2.SDL_FPoint(cx + (lx * co - ly * s) * cam.zoom, cy + (lx * s + ly * co) * cam.zoom), col, SDL2.SDL_FPoint(0, 0))
    end
    SDL2.SDL_RenderGeometry(ren, C_NULL, q, 4, QUAD_IDX, 6)
    true
end

function draw_cmds(ren, atlas::Atlas, ms::MapScene, w::Sim.World, cam::Camera, from::Int, to::Int)
    @inbounds for k in from:to
        c = ms.cmds[k]
        if c.frame < 0
            draw_rect(ren, ms.quad, cam, c)
            continue
        end
        fid = c.frame; sx = c.sx; sy = c.sy
        alpha = c.alpha
        if c.owner != 0
            if !w.obsAlive[c.owner]
                c.residue == 0 && continue
                fid = c.residue
            elseif !isinf(w.obsHealth[c.owner])
                f = Float32(w.obsHealth[c.owner] / w.obsMaxHealth[c.owner])
                k2 = c.shrink + (1f0 - c.shrink) * f
                sx *= k2; sy *= k2
            end
        end
        if c.bld != 0
            a = ms.ceilAlpha[c.bld]
            a < 0.01f0 && continue
            alpha = round(UInt8, alpha * a)
        end
        f = atlas.frames[fid]
        tinted = c.tint != 0xffffff
        tinted && SDL2.SDL_SetTextureColorMod(f.tex, (c.tint >> 16) % UInt8, (c.tint >> 8) % UInt8, c.tint % UInt8)
        alpha != 0xff && SDL2.SDL_SetTextureAlphaMod(f.tex, alpha)
        draw_frame(ren, f, cam, c.x, c.y, c.rot, sx, sy)
        tinted && SDL2.SDL_SetTextureColorMod(f.tex, 0xff, 0xff, 0xff)
        alpha != 0xff && SDL2.SDL_SetTextureAlphaMod(f.tex, 0xff)
    end
end

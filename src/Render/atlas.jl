struct Frame
    tex::Ptr{SDL2.SDL_Texture}
    src::SDL2.SDL_Rect   # region in the sheet, in sheet orientation
    w::Float32           # trimmed size in logical (1x) pixels, unrotated
    h::Float32
    ox::Float32          # trimmed-centre offset from the source centre, unrotated
    oy::Float32
    rotated::Bool
end

struct Atlas
    frames::Vector{Frame}
    index::Dict{String,Int}
    textures::Vector{Ptr{SDL2.SDL_Texture}}
end

"""
Load every `<prefix>*.png.json` hash atlas in `dir`. Frames packed with
`rotated: true` sit in the sheet turned 90° clockwise, so their sheet region
is `h × w` and they are drawn turned back by -90°.
"""
function load_atlas(ren, dir::String, prefix::String)
    frames = Frame[]; index = Dict{String,Int}(); texs = Ptr{SDL2.SDL_Texture}[]
    for jf in sort(filter(f -> startswith(f, prefix) && endswith(f, ".png.json"), readdir(dir)))
        meta = JSON3.read(read(joinpath(dir, jf)))
        tex = SDL2.IMG_LoadTexture(ren, joinpath(dir, String(meta.meta.image)))
        tex == C_NULL && error("IMG_LoadTexture failed for $(meta.meta.image): $(unsafe_string(SDL2.SDL_GetError()))")
        SDL2.SDL_SetTextureBlendMode(tex, SDL2.SDL_BLENDMODE_BLEND)
        push!(texs, tex)
        inv = 1f0 / Float32(get(meta.meta, :scale, 1))
        for (name, f) in pairs(meta.frames)
            fr = f.frame; sss = f.spriteSourceSize; ss = f.sourceSize
            rot = get(f, :rotated, false) === true
            src = rot ? SDL2.SDL_Rect(fr.x, fr.y, fr.h, fr.w) : SDL2.SDL_Rect(fr.x, fr.y, fr.w, fr.h)
            ox = (sss.x + fr.w / 2 - ss.w / 2) * inv
            oy = (sss.y + fr.h / 2 - ss.h / 2) * inv
            push!(frames, Frame(tex, src, fr.w * inv, fr.h * inv, ox, oy, rot))
            index[String(name)] = length(frames)
        end
    end
    Atlas(frames, index, texs)
end

"""Load a standalone PNG as its own texture and register it in the atlas lookup under `name`."""
function register_image!(a::Atlas, ren, path::String, name::String)
    tex = SDL2.IMG_LoadTexture(ren, path)
    tex == C_NULL && error("IMG_LoadTexture failed for $path: $(unsafe_string(SDL2.SDL_GetError()))")
    SDL2.SDL_SetTextureBlendMode(tex, SDL2.SDL_BLENDMODE_BLEND)
    w, h = Ref{Cint}(0), Ref{Cint}(0)
    SDL2.SDL_QueryTexture(tex, C_NULL, C_NULL, w, h)
    push!(a.textures, tex)
    push!(a.frames, Frame(tex, SDL2.SDL_Rect(0, 0, w[], h[]), w[], h[], 0f0, 0f0, false))
    a.index[name] = length(a.frames)
end

frame_id(a::Atlas, name::AbstractString) = Int32(get(a.index, name, 0))

struct Camera
    x::Float32; y::Float32   # world pixel at screen centre
    zoom::Float32            # screen px per world pixel
    hw::Float32; hh::Float32 # half screen size
end

@inline world_to_screen(cam::Camera, x, y) = ((Float32(x) * PIXI_SCALE - cam.x) * cam.zoom + cam.hw, (Float32(y) * PIXI_SCALE - cam.y) * cam.zoom + cam.hh)
@inline screen_to_world(cam::Camera, sx, sy) = (((Float32(sx) - cam.hw) / cam.zoom + cam.x) / PIXI_SCALE, ((Float32(sy) - cam.hh) / cam.zoom + cam.y) / PIXI_SCALE)

"""
Draw frame `f` with its anchor (source centre) at world pixel `(x, y)`,
rotated `rot` radians clockwise and scaled `(sx, sy)`.
"""
@inline function draw_frame(ren, f::Frame, cam::Camera, x::Float32, y::Float32, rot::Float32, sx::Float32, sy::Float32)
    s, c = sincos(rot)
    ox = f.ox * sx; oy = f.oy * sy
    cx = (x + ox * c - oy * s - cam.x) * cam.zoom + cam.hw
    cy = (y + ox * s + oy * c - cam.y) * cam.zoom + cam.hh
    if f.rotated
        w = f.h * sy * cam.zoom; h = f.w * sx * cam.zoom; ang = rad2deg(rot) - 90.0
    else
        w = f.w * sx * cam.zoom; h = f.h * sy * cam.zoom; ang = Float64(rad2deg(rot))
    end
    r = max(w, h)
    (cx + r < 0 || cy + r < 0 || cx - r > 2cam.hw || cy - r > 2cam.hh) && return false
    dst = Ref(SDL2.SDL_FRect(cx - w / 2, cy - h / 2, w, h))
    src = Ref(f.src)
    SDL2.SDL_RenderCopyExF(ren, f.tex, src, dst, ang, C_NULL, SDL2.SDL_FLIP_NONE)
    return true
end

"""Draw frame `f` centred at screen pixel `(cx, cy)` scaled by `s`, ignoring the camera (HUD icons)."""
function draw_frame_screen(ren, f::Frame, cx::Float32, cy::Float32, s::Float32, rot::Float32 = 0f0)
    if f.rotated
        w = f.h * s; h = f.w * s; ang = rad2deg(rot) - 90.0
    else
        w = f.w * s; h = f.h * s; ang = Float64(rad2deg(rot))
    end
    dst = Ref(SDL2.SDL_FRect(cx - w / 2, cy - h / 2, w, h))
    SDL2.SDL_RenderCopyExF(ren, f.tex, Ref(f.src), dst, ang, C_NULL, SDL2.SDL_FLIP_NONE)
    nothing
end

function save_png(ren, path)
    w, h = Ref{Cint}(0), Ref{Cint}(0)
    SDL2.SDL_GetRendererOutputSize(ren, w, h)
    surf = SDL2.SDL_CreateRGBSurfaceWithFormat(0, w[], h[], 32, SDL2.SDL_PIXELFORMAT_ARGB8888)
    s = unsafe_load(surf)
    rc = SDL2.SDL_RenderReadPixels(ren, C_NULL, SDL2.SDL_PIXELFORMAT_ARGB8888, s.pixels, s.pitch)
    mkpath(dirname(path))
    SDL2.IMG_SavePNG(surf, path)
    SDL2.SDL_FreeSurface(surf)
    rc
end

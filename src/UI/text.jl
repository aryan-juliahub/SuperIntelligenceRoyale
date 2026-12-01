const FIRST_CHAR = 32
const LAST_CHAR = 126

"""Printable ASCII baked into one texture; `rects[c - 31]` is the glyph cell of byte `c`."""
struct Font
    tex::Ptr{SDL2.SDL_Texture}
    rects::Vector{SDL2.SDL_Rect}
    adv::Vector{Int32}
    height::Int32
end

function load_font(ren, path::String, px::Int)
    f = SDL2.TTF_OpenFont(path, px)
    f == C_NULL && error("TTF_OpenFont failed for $path")
    h = SDL2.TTF_FontHeight(f)
    white = SDL2.SDL_Color(0xff, 0xff, 0xff, 0xff)
    surfs = Ptr{SDL2.SDL_Surface}[]; adv = Int32[]
    for c in FIRST_CHAR:LAST_CHAR
        s = SDL2.TTF_RenderGlyph_Blended(f, UInt16(c), white)
        push!(surfs, s)
        a = Ref{Cint}(0)
        SDL2.TTF_GlyphMetrics(f, UInt16(c), C_NULL, C_NULL, C_NULL, C_NULL, a)
        push!(adv, a[])
    end
    widths = [s == C_NULL ? 0 : unsafe_load(s).w for s in surfs]
    W = sum(widths) + 2length(widths)
    atlas = SDL2.SDL_CreateRGBSurfaceWithFormat(0, W, h, 32, SDL2.SDL_PIXELFORMAT_ARGB8888)
    rects = SDL2.SDL_Rect[]; x = 0
    for (k, s) in enumerate(surfs)
        w = widths[k]
        if s != C_NULL
            SDL2.SDL_SetSurfaceBlendMode(s, SDL2.SDL_BLENDMODE_NONE)
            SDL2.SDL_UpperBlit(s, C_NULL, atlas, Ref(SDL2.SDL_Rect(x, 0, w, h)))
            SDL2.SDL_FreeSurface(s)
        end
        push!(rects, SDL2.SDL_Rect(x, 0, w, h)); x += w + 2
    end
    tex = SDL2.SDL_CreateTextureFromSurface(ren, atlas)
    SDL2.SDL_SetTextureBlendMode(tex, SDL2.SDL_BLENDMODE_BLEND)
    SDL2.SDL_FreeSurface(atlas)
    SDL2.TTF_CloseFont(f)
    Font(tex, rects, adv, h)
end

"""Reusable byte buffer for composing HUD strings without allocating."""
mutable struct TextBuf
    b::Vector{UInt8}
    n::Int
end
TextBuf() = TextBuf(zeros(UInt8, 256), 0)

clear!(t::TextBuf) = (t.n = 0; t)
function puts!(t::TextBuf, s::AbstractString)
    @inbounds for c in codeunits(s)
        t.n < length(t.b) || break
        t.n += 1; t.b[t.n] = c
    end
    t
end
function puti!(t::TextBuf, v::Integer; width = 0)
    v < 0 && (puts!(t, "-"); v = -v)
    d = 1; x = v
    while x >= 10; x ÷= 10; d += 1; end
    for _ in d+1:width; puts!(t, "0"); end
    p = t.n + d
    p > length(t.b) && return t
    x = v
    @inbounds for k in 0:d-1
        t.b[p-k] = UInt8('0') + UInt8(x % 10); x ÷= 10
    end
    t.n = p
    t
end

@inline nbytes(s::AbstractString) = ncodeunits(s)
@inline nbytes(t::TextBuf) = t.n
@inline byteat(s::AbstractString, k) = codeunit(s, k)
@inline byteat(t::TextBuf, k) = @inbounds t.b[k]

function text_width(f::Font, s, scale::Float32 = 1f0)
    w = 0
    @inbounds for k in 1:nbytes(s)
        c = Int(byteat(s, k))
        (FIRST_CHAR <= c <= LAST_CHAR) || continue
        w += f.adv[c-FIRST_CHAR+1]
    end
    w * scale
end

"""Draw `s` with its left (align 0), centre (0.5) or right (1) edge at x and its top at y."""
function draw_text(ren, f::Font, s, x::Real, y::Real, col::NTuple{4,UInt8}; align = 0f0, scale = 1f0, shadow = true)
    x0 = Float32(x) - Float32(align) * text_width(f, s, Float32(scale)); y0 = Float32(y)
    if shadow
        SDL2.SDL_SetTextureColorMod(f.tex, 0, 0, 0)
        SDL2.SDL_SetTextureAlphaMod(f.tex, UInt8(col[4] ÷ 2))
        glyphs(ren, f, s, x0 + 2f0 * scale, y0 + 2f0 * scale, Float32(scale))
    end
    SDL2.SDL_SetTextureColorMod(f.tex, col[1], col[2], col[3])
    SDL2.SDL_SetTextureAlphaMod(f.tex, col[4])
    glyphs(ren, f, s, x0, y0, Float32(scale))
    nothing
end

function glyphs(ren, f::Font, s, x::Float32, y::Float32, scale::Float32)
    @inbounds for k in 1:nbytes(s)
        c = Int(byteat(s, k))
        (FIRST_CHAR <= c <= LAST_CHAR) || continue
        i = c - FIRST_CHAR + 1
        r = f.rects[i]
        if r.w > 0
            SDL2.SDL_RenderCopyF(ren, f.tex, Ref(r), Ref(SDL2.SDL_FRect(x, y, r.w * scale, r.h * scale)))
        end
        x += f.adv[i] * scale
    end
end

module Input

using JulGame: SDL2

export InputState, poll!

const K = SDL2
const TRACKED = (K.SDL_SCANCODE_W, K.SDL_SCANCODE_A, K.SDL_SCANCODE_S, K.SDL_SCANCODE_D,
                 K.SDL_SCANCODE_UP, K.SDL_SCANCODE_LEFT, K.SDL_SCANCODE_DOWN, K.SDL_SCANCODE_RIGHT,
                 K.SDL_SCANCODE_R, K.SDL_SCANCODE_F, K.SDL_SCANCODE_E, K.SDL_SCANCODE_1, K.SDL_SCANCODE_2,
                 K.SDL_SCANCODE_3, K.SDL_SCANCODE_RETURN, K.SDL_SCANCODE_ESCAPE, K.SDL_SCANCODE_SPACE,
                 K.SDL_SCANCODE_M, K.SDL_SCANCODE_Q)

"""
Player intent for one frame, in render-output pixels for the mouse. Edge flags
(`reload`, `interact`, `slot`, …) are true only on the frame the key went down.
With `scripted` set, `poll!` leaves every field to the caller (autoplay).
"""
mutable struct InputState
    moveX::Float64; moveY::Float64
    mouseX::Float64; mouseY::Float64
    fire::Bool
    click::Bool
    reload::Bool; interact::Bool; slot::Int8
    enter::Bool; escape::Bool; space::Bool; mute::Bool; swap::Bool
    held::Vector{Bool}
    prevMouse::Bool
    mx::Base.RefValue{Cint}; my::Base.RefValue{Cint}
    ww::Base.RefValue{Cint}; wh::Base.RefValue{Cint}
    ow::Base.RefValue{Cint}; oh::Base.RefValue{Cint}
    scripted::Bool
end

InputState() = InputState(0, 0, 0, 0, false, false, false, false, 0, false, false, false, false, false,
                          fill(false, length(TRACKED)), false, Ref{Cint}(0), Ref{Cint}(0), Ref{Cint}(0), Ref{Cint}(0),
                          Ref{Cint}(0), Ref{Cint}(0), false)

function clear_edges!(s::InputState)
    s.click = false; s.reload = false; s.interact = false; s.slot = 0
    s.enter = false; s.escape = false; s.space = false; s.mute = false; s.swap = false
end

"""Read keyboard and mouse state from SDL (JulGame has already pumped events this frame)."""
function poll!(s::InputState, ren::Ptr{SDL2.SDL_Renderer})
    s.scripted && return s
    clear_edges!(s)
    ks = SDL2.SDL_GetKeyboardState(C_NULL)
    down(k) = unsafe_load(ks, Int(k) + 1) != 0
    @inbounds for (n, k) in enumerate(TRACKED)
        d = down(k)
        if d && !s.held[n]
            k == K.SDL_SCANCODE_R && (s.reload = true)
            (k == K.SDL_SCANCODE_F || k == K.SDL_SCANCODE_E) && (s.interact = true)
            k == K.SDL_SCANCODE_1 && (s.slot = 1)
            k == K.SDL_SCANCODE_2 && (s.slot = 2)
            k == K.SDL_SCANCODE_3 && (s.slot = 3)
            k == K.SDL_SCANCODE_Q && (s.swap = true)
            k == K.SDL_SCANCODE_RETURN && (s.enter = true)
            k == K.SDL_SCANCODE_ESCAPE && (s.escape = true)
            k == K.SDL_SCANCODE_SPACE && (s.space = true)
            k == K.SDL_SCANCODE_M && (s.mute = true)
        end
        s.held[n] = d
    end
    s.moveX = (down(K.SDL_SCANCODE_D) || down(K.SDL_SCANCODE_RIGHT)) - (down(K.SDL_SCANCODE_A) || down(K.SDL_SCANCODE_LEFT))
    s.moveY = (down(K.SDL_SCANCODE_S) || down(K.SDL_SCANCODE_DOWN)) - (down(K.SDL_SCANCODE_W) || down(K.SDL_SCANCODE_UP))
    if s.moveX != 0 && s.moveY != 0
        s.moveX *= sqrt(0.5); s.moveY *= sqrt(0.5)
    end
    buttons = SDL2.SDL_GetMouseState(s.mx, s.my)
    win = SDL2.SDL_RenderGetWindow(ren)
    SDL2.SDL_GetWindowSize(win, s.ww, s.wh)
    SDL2.SDL_GetRendererOutputSize(ren, s.ow, s.oh)
    kx = s.ww[] > 0 ? s.ow[] / s.ww[] : 1.0; ky = s.wh[] > 0 ? s.oh[] / s.wh[] : 1.0
    s.mouseX = s.mx[] * kx; s.mouseY = s.my[] * ky
    left = (buttons & UInt32(1)) != 0
    s.fire = left
    s.click = left && !s.prevMouse
    s.prevMouse = left
    s
end

end

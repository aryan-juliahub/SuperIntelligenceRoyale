module Audio

using JulGame: SDL2
using ..Data
using ..Sim
using ..Sim: World

export Sounds, load_sounds, play_events!, play_ui!, start_music!, stop_music!

const CHANNELS = 48
const SHOT_RANGE = 150.0
const NEAR_RANGE = 60.0

const Chunk = Ptr{SDL2.Mix_Chunk}

mutable struct Sounds
    ok::Bool
    muted::Bool
    gunFire::Vector{Chunk}; gunReload::Vector{Chunk}; gunSwitch::Vector{Chunk}
    hit::NTuple{2,Chunk}
    obsHit::Matrix{Chunk}        # (variant 1:2, obstacle info)
    obsDestroy::Vector{Chunk}
    pickup::Chunk; ammoPickup::Chunk; click::Chunk; swing::Chunk; defaultSwitch::Chunk; fistHit::Chunk
    music::Ptr{SDL2.Mix_Music}
    cursor::Int
end

function load_chunk!(cache, dir, name)
    get!(cache, name) do
        p = joinpath(dir, name * ".mp3")
        isfile(p) ? SDL2.Mix_LoadWAV(p) : Chunk(C_NULL)
    end
end

"""Reopen the mixer at 44.1 kHz and decode the sounds a match can play."""
function load_sounds(assets::String, data::GameData)
    SDL2.Mix_CloseAudio()
    ok = SDL2.Mix_OpenAudio(44100, SDL2.MIX_DEFAULT_FORMAT, 2, 1024) == 0
    ok || @warn "audio disabled: $(unsafe_string(SDL2.SDL_GetError()))"
    ok && SDL2.Mix_AllocateChannels(CHANNELS)
    dir = joinpath(assets, "audio", "sounds")
    cache = Dict{String,Chunk}()
    L(name) = ok ? load_chunk!(cache, dir, name) : Chunk(C_NULL)
    fire = Chunk[g.lootable ? L(g.id * "_fire") : C_NULL for g in data.guns]
    rel = Chunk[g.lootable ? L(g.id * "_reload") : C_NULL for g in data.guns]
    sw = Chunk[g.lootable ? L(g.id * "_switch") : C_NULL for g in data.guns]
    snd(mat, kind) = (mat == "crate" && kind == "hit") ? "wood" : mat == "cardboard" ? (kind == "hit" ? "stone" : "crate") :
                     mat == "iron" ? (kind == "hit" ? "metal_light" : "appliance") : mat == "ice" ? "glass" :
                     mat == "pumpkin" && kind == "hit" ? "stone" : mat == "trash_bag" && kind == "hit" ? "sand" : mat
    infos = data.obstacleInfos
    oh = Matrix{Chunk}(undef, 2, length(infos)); od = Vector{Chunk}(undef, length(infos))
    for (k, o) in enumerate(infos)
        oh[1, k] = L(snd(o.material, "hit") * "_hit_1"); oh[2, k] = L(snd(o.material, "hit") * "_hit_2")
        od[k] = L(snd(o.material, "destroyed") * "_destroyed")
    end
    music = ok ? SDL2.Mix_LoadMUS(joinpath(assets, "audio", "music", "menu_music.mp3")) : Ptr{SDL2.Mix_Music}(C_NULL)
    Sounds(ok, false, fire, rel, sw, (L("player_hit_1"), L("player_hit_2")), oh, od,
           L("pickup"), L("ammo_pickup"), L("gun_click"), L("swing"), L("default_switch"), L("player_hit_1"), music, 0)
end

"""Play `c` from world position (x, y) heard at (lx, ly): volume falls off with distance, pan follows dx."""
function play_at!(s::Sounds, c::Chunk, x, y, lx, ly, range, vol = 1.0)
    (s.ok && !s.muted && c != C_NULL) || return
    dx = x - lx; d = hypot(dx, y - ly)
    f = 1 - d / range
    f <= 0 && return
    ch = SDL2.Mix_PlayChannel(-1, c, 0)
    ch < 0 && return
    SDL2.Mix_Volume(ch, clamp(round(Int, 128 * vol * f * f), 1, 128))
    p = clamp(dx / (0.5 * range), -1.0, 1.0)
    SDL2.Mix_SetPanning(ch, round(UInt8, 255 * min(1.0, 1 - p)), round(UInt8, 255 * min(1.0, 1 + p)))
    nothing
end

play_ui!(s::Sounds, c::Chunk) = play_at!(s, c, 0.0, 0.0, 0.0, 0.0, 1.0)

"""Sounds for every sim event since the last call, heard from (lx, ly)."""
function play_events!(s::Sounds, w::World, lx, ly)
    ev = w.events
    h = ev.head[]
    s.cursor = max(s.cursor, h - Sim.EVENT_CAP)
    while s.cursor < h
        s.cursor += 1
        k = Sim.evslot(s.cursor)
        @inbounds kind = ev.kind[k]; x = Float64(ev.x[k]); y = Float64(ev.y[k]); a = ev.a[k]; b = ev.b[k]
        if kind == Sim.EV_SHOT
            play_at!(s, s.gunFire[b], x, y, lx, ly, SHOT_RANGE, 0.8)
        elseif kind == Sim.EV_PUNCH
            play_at!(s, s.swing, x, y, lx, ly, NEAR_RANGE, 0.6)
        elseif kind == Sim.EV_HIT_PLAYER
            play_at!(s, s.hit[1 + (s.cursor & 1)], x, y, lx, ly, NEAR_RANGE)
        elseif kind == Sim.EV_HIT_OBS && b != 0
            play_at!(s, s.obsHit[1 + (s.cursor & 1), b], x, y, lx, ly, NEAR_RANGE, 0.6)
        elseif kind == Sim.EV_DESTROY_OBS && b != 0
            play_at!(s, s.obsDestroy[b], x, y, lx, ly, NEAR_RANGE * 1.5)
        elseif kind == Sim.EV_RELOAD
            play_at!(s, s.gunReload[b], x, y, lx, ly, NEAR_RANGE)
        elseif kind == Sim.EV_PICKUP
            play_at!(s, b == LOOT_AMMO ? s.ammoPickup : s.pickup, x, y, lx, ly, NEAR_RANGE * 0.5)
        elseif kind == Sim.EV_SWITCH
            play_at!(s, b == 0 ? s.defaultSwitch : s.gunSwitch[b], x, y, lx, ly, NEAR_RANGE * 0.5, 0.7)
        elseif kind == Sim.EV_EMPTY
            play_at!(s, s.click, x, y, lx, ly, NEAR_RANGE * 0.5)
        end
    end
end

"""Skip events already emitted (e.g. on a new match) without playing them."""
sync!(s::Sounds, w::World) = (s.cursor = w.events.head[]; s)

function start_music!(s::Sounds)
    (s.ok && s.music != C_NULL && SDL2.Mix_PlayingMusic() == 0) || return
    SDL2.Mix_VolumeMusic(48)
    SDL2.Mix_PlayMusic(s.music, -1)
end
stop_music!(s::Sounds) = s.ok && SDL2.Mix_FadeOutMusic(800)

end

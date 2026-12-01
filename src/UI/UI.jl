module UI

using JulGame: SDL2
using ..Data
using ..Sim
using ..Sim: World, SLOT_FISTS, active_gun
using ..Render
using ..Render: Renderer, draw_frame_screen, draw_minimap

export UIState, load_ui, draw_hud!, draw_title!, draw_end!, record_kill!

include("text.jl")

const WHITE = (0xff, 0xff, 0xff, 0xff)
const GREY = (0xc8, 0xc8, 0xc8, 0xff)
const YELLOW = (0xff, 0xd8, 0x40, 0xff)
const RED = (0xff, 0x50, 0x50, 0xff)
const BOX = (0x00, 0x00, 0x00, 0x80)
const FEED = 6

mutable struct UIState
    small::Font; medium::Font; large::Font; huge::Font
    buf::TextBuf
    names::Vector{String}
    feedVictim::Vector{Int32}; feedKiller::Vector{Int32}; feedWeapon::Vector{Int32}; feedTime::Vector{Float64}
    feedN::Int
    u::Float32
end

function load_ui(ren, assets::String, nplayers::Int, outH::Int)
    u = outH / 720f0
    fonts = joinpath(assets, "fonts")
    f(name, px) = load_font(ren, joinpath(fonts, name), round(Int, px * u))
    names = String[i == 1 ? "You" : "Bot $(i - 1)" for i in 1:nplayers]
    UIState(f("Inter-SemiBold.ttf", 15), f("Inter-Bold.ttf", 20), f("Inter-Bold.ttf", 34), f("Inter-Bold.ttf", 64),
            TextBuf(), names, zeros(Int32, FEED), zeros(Int32, FEED), zeros(Int32, FEED), fill(-1e9, FEED), 0, u)
end

"""Kill-feed names: "You" for the human; bots are "<skin label> 12", or "Bot 12" when skins have no labels."""
function set_names!(ui::UIState, face::Vector{Int8}, labels::Vector{String})
    for i in eachindex(ui.names)
        ui.names[i] = i == 1 ? "You" : (isempty(labels) ? "Bot" : labels[face[i]]) * " " * string(i - 1)
    end
end

function record_kill!(ui::UIState, victim, killer, weapon, now)
    ui.feedN += 1
    k = mod1(ui.feedN, FEED)
    ui.feedVictim[k] = victim; ui.feedKiller[k] = killer; ui.feedWeapon[k] = weapon; ui.feedTime[k] = now
end

function fill_rect(ren, x, y, w, h, col)
    SDL2.SDL_SetRenderDrawBlendMode(ren, SDL2.SDL_BLENDMODE_BLEND)
    SDL2.SDL_SetRenderDrawColor(ren, col[1], col[2], col[3], col[4])
    SDL2.SDL_RenderFillRectF(ren, Ref(SDL2.SDL_FRect(Float32(x), Float32(y), Float32(w), Float32(h))))
end

function item_name(w::World, g)
    g > 0 ? w.data.guns[g].name : g == 0 ? "Fists" : "the gas"
end

function draw_feed(ui::UIState, ren, w::World, x::Float32, y::Float32)
    t = ui.buf; u = ui.u
    row = 0
    for back in 0:FEED-1
        n = ui.feedN - back
        n <= 0 && break
        k = mod1(n, FEED)
        age = w.now - ui.feedTime[k]
        age > 7000 && continue
        clear!(t)
        v = ui.feedVictim[k]; kk = ui.feedKiller[k]; wp = ui.feedWeapon[k]
        if kk == 0 || kk == v
            puts!(t, ui.names[v]); puts!(t, wp < 0 ? " died to the gas" : " died")
        else
            puts!(t, ui.names[kk]); puts!(t, " killed "); puts!(t, ui.names[v]); puts!(t, " with "); puts!(t, item_name(w, wp))
        end
        tw = text_width(ui.small, t)
        involved = v == 1 || kk == 1
        fill_rect(ren, x - tw - 12u, y + row * 26u, tw + 12u, 24u, involved ? (0x80, 0x20, 0x20, 0xa0) : BOX)
        draw_text(ren, ui.small, t, x - 6u, y + row * 26u + 3u, WHITE; align = 1f0)
        row += 1
    end
end

"""In-game HUD for the player being watched: health, ammo, slots, alive count, kill feed, minimap, gas timer."""
function draw_hud!(ui::UIState, r::Renderer, w::World, viewer::Int, pickup::Int)
    ren = r.ren; u = ui.u; t = ui.buf
    W = Float32(r.outW); H = Float32(r.outH)
    pl = w.pl
    # alive / kills, top right
    clear!(t); puti!(t, w.alive); puts!(t, " ALIVE")
    tw = text_width(ui.medium, t)
    fill_rect(ren, W - tw - 34u, 14u, tw + 20u, 34u, BOX)
    draw_text(ren, ui.medium, t, W - 24u, 18u, WHITE; align = 1f0)
    if viewer != 0
        clear!(t); puti!(t, pl.kills[viewer]); puts!(t, pl.kills[viewer] == 1 ? " KILL" : " KILLS")
        tw2 = text_width(ui.medium, t)
        fill_rect(ren, W - tw - tw2 - 64u, 14u, tw2 + 20u, 34u, BOX)
        draw_text(ren, ui.medium, t, W - tw - 54u, 18u, WHITE; align = 1f0)
    end
    draw_feed(ui, ren, w, W - 14u, 58u)
    # minimap and gas, top left
    mm = 190u
    draw_minimap(r, w, 14u, 14u, mm, viewer)
    gs = w.gas
    clear!(t)
    secs = round(Int, Sim.gas_seconds_left(w))
    if gs.state == 1
        puts!(t, "Gas closing in "); puti!(t, secs ÷ 60); puts!(t, ":"); puti!(t, secs % 60; width = 2)
    elseif gs.state == 2
        puts!(t, "Gas advancing! "); puti!(t, secs ÷ 60); puts!(t, ":"); puti!(t, secs % 60; width = 2)
    else
        puts!(t, "Waiting for gas")
    end
    fill_rect(ren, 11u, 14u + mm + 6u, mm + 6u, 26u, BOX)
    draw_text(ren, ui.small, t, 14u + mm / 2, 14u + mm + 10u, gs.state == 2 ? RED : WHITE; align = 0.5f0)
    viewer == 0 && return
    # health bar, bottom centre
    bw = 420u; bh = 26u; bx = W / 2 - bw / 2; by = H - bh - 18u
    hp = Float32(clamp(pl.health[viewer], 0.0, 100.0))
    fill_rect(ren, bx - 3u, by - 3u, bw + 6u, bh + 6u, BOX)
    col = hp > 60 ? (0xf0, 0xf0, 0xf0, 0xff) : hp > 25 ? (0xff, 0xa0, 0xa0, 0xff) : (0xff, 0x30, 0x30, 0xff)
    fill_rect(ren, bx, by, bw * hp / 100, bh, col)
    clear!(t); puti!(t, ceil(Int, hp))
    draw_text(ren, ui.small, t, W / 2, by + 3u, hp > 55 ? (0x20, 0x20, 0x20, 0xff) : WHITE; align = 0.5f0, shadow = false)
    # ammo above the bar
    g = active_gun(pl, viewer)
    if g != 0
        gd = w.data.guns[g]; s = pl.active[viewer]
        mag = pl.mag[s, viewer]; res = pl.ammo[gd.ammo, viewer]
        clear!(t); puti!(t, mag)
        fill_rect(ren, W / 2 - 110u, by - 58u, 220u, 50u, BOX)
        draw_text(ren, ui.large, t, W / 2 - 14u, by - 56u, mag == 0 ? RED : WHITE; align = 1f0)
        clear!(t); puti!(t, res)
        draw_text(ren, ui.medium, t, W / 2 + 14u, by - 44u, GREY)
        fill_rect(ren, W / 2 - 1u, by - 50u, 2u, 36u, GREY)
        if viewer != 1
        elseif pl.reloadEnd[viewer] != 0
            draw_text(ren, ui.medium, "Reloading...", W / 2, H / 2 + 60u, WHITE; align = 0.5f0)
        elseif mag == 0 && res == 0
            draw_text(ren, ui.medium, "No ammo", W / 2, H / 2 + 60u, RED; align = 0.5f0)
        end
    end
    # weapon slots, bottom right
    sw = 250u; sh = 44u
    for s in 1:3
        sy = H - 18u - (4 - s) * (sh + 6u)
        sx = W - sw - 16u
        active = pl.active[viewer] == s
        fill_rect(ren, sx, sy, sw, sh, active ? (0x00, 0x00, 0x00, 0xb8) : (0x00, 0x00, 0x00, 0x60))
        active && fill_rect(ren, sx, sy, 4u, sh, YELLOW)
        clear!(t); puti!(t, s)
        draw_text(ren, ui.small, t, sx + 10u, sy + 4u, GREY)
        gg = s == 3 ? Int32(0) : pl.gun[s, viewer]
        if s == 3 || gg != 0
            draw_text(ren, ui.medium, s == 3 ? "Fists" : w.data.guns[gg].name, sx + 28u, sy + 10u, active ? WHITE : GREY)
        end
        if gg != 0
            clear!(t); puti!(t, pl.mag[s, viewer])
            draw_text(ren, ui.small, t, sx + sw - 10u, sy + 14u, GREY; align = 1f0)
            ic = r.gunIcon[gg]
            ic != 0 && draw_frame_screen(ren, r.atlas.frames[ic], sx + sw - 70u, sy + sh / 2, 0.4f0 * u)
        end
    end
    # ammo reserves, above the slots
    ay = H - 18u - 3 * (sh + 6u) - 28u; ax = W - 16u
    for a in eachindex(w.data.ammos)
        c = pl.ammo[a, viewer]
        c <= 0 && continue
        clear!(t); puts!(t, w.data.ammos[a].name); puts!(t, "  "); puti!(t, c)
        col = w.data.ammos[a].color
        draw_text(ren, ui.small, t, ax, ay, (col[1], col[2], col[3], 0xff); align = 1f0)
        ay -= 22u
    end
    # pickup prompt
    if pickup != 0
        lp = w.loot
        clear!(t); puts!(t, "[F] Pick up ")
        if lp.kind[pickup] == LOOT_GUN
            puts!(t, w.data.guns[lp.item[pickup]].name)
        else
            puts!(t, w.data.ammos[lp.item[pickup]].name); puts!(t, " x"); puti!(t, lp.count[pickup])
        end
        tw = text_width(ui.medium, t)
        fill_rect(ren, W / 2 - tw / 2 - 12u, H / 2 + 90u, tw + 24u, 34u, BOX)
        draw_text(ren, ui.medium, t, W / 2, H / 2 + 94u, WHITE; align = 0.5f0)
    end
    if Sim.in_gas(w, pl.x[viewer], pl.y[viewer]) && pl.alive[viewer]
        draw_text(ren, ui.medium, "You are in the gas!", W / 2, 70u, RED; align = 0.5f0)
    end
end

const CONTROLS = ("WASD / arrows   move", "Mouse   aim", "Left click   shoot / punch", "R   reload",
                  "1 / 2 / 3   switch slot", "F or E   pick up", "M   mute", "Esc   back / quit")

function draw_title!(ui::UIState, r::Renderer, t::Float64)
    ren = r.ren; u = ui.u; W = Float32(r.outW); H = Float32(r.outH)
    fill_rect(ren, 0, 0, W, H, (0x05, 0x0a, 0x12, 0x90))
    draw_text(ren, ui.huge, "SuperIntelligence", W / 2, H * 0.08f0, WHITE; align = 0.5f0)
    draw_text(ren, ui.large, "R O Y A L E", W / 2, H * 0.08f0 + 78u, YELLOW; align = 0.5f0)
    draw_text(ren, ui.medium, "Offline battle royale: you against 79 bots", W / 2, H * 0.08f0 + 128u, GREY; align = 0.5f0)
    a = UInt8(round(Int, 160 + 95 * sin(t * 3)))
    draw_text(ren, ui.large, "Click or press ENTER to play", W / 2, H * 0.42f0, (0xff, 0xd8, 0x40, a); align = 0.5f0)
    bw = 420u; bx = W / 2 - bw / 2; by = H * 0.56f0
    fill_rect(ren, bx, by, bw, (length(CONTROLS) * 26 + 20) * u, BOX)
    for (k, line) in enumerate(CONTROLS)
        draw_text(ren, ui.small, line, W / 2, by + 10u + (k - 1) * 26u, WHITE; align = 0.5f0)
    end
    draw_text(ren, ui.small, "Built on suroi (GPL-3.0). Fonts: Inter (OFL).", W / 2, H - 30u, GREY; align = 0.5f0)
end

"""Death or victory card over the running game."""
function draw_end!(ui::UIState, r::Renderer, w::World, won::Bool, spectating::Int)
    ren = r.ren; u = ui.u; W = Float32(r.outW); H = Float32(r.outH); t = ui.buf
    pl = w.pl
    bw = 620u; bh = 232u; bx = W / 2 - bw / 2; by = H * 0.07f0
    fill_rect(ren, bx, by, bw, bh, (0x00, 0x00, 0x00, 0xb0))
    if won
        draw_text(ren, ui.large, "Winner winner chicken dinner!", W / 2, by + 18u, YELLOW; align = 0.5f0)
    else
        draw_text(ren, ui.large, "You died", W / 2, by + 18u, RED; align = 0.5f0)
    end
    clear!(t); puts!(t, "Placed #"); puti!(t, max(pl.place[1], 1)); puts!(t, " of "); puti!(t, w.n)
    draw_text(ren, ui.medium, t, W / 2, by + 72u, WHITE; align = 0.5f0)
    clear!(t); puts!(t, "Kills "); puti!(t, pl.kills[1]); puts!(t, "    Damage dealt "); puti!(t, round(Int, pl.damageDealt[1]))
    draw_text(ren, ui.medium, t, W / 2, by + 104u, GREY; align = 0.5f0)
    if !won
        k = pl.killer[1]
        clear!(t)
        if k == 0
            puts!(t, "Killed by the gas")
        else
            puts!(t, "Killed by "); puts!(t, ui.names[k])
        end
        draw_text(ren, ui.medium, t, W / 2, by + 136u, GREY; align = 0.5f0)
        if w.over && w.winner != 0
            clear!(t); puts!(t, ui.names[w.winner]); puts!(t, " won the match")
            draw_text(ren, ui.small, t, W / 2, by + 166u, YELLOW; align = 0.5f0)
        elseif spectating != 0
            clear!(t); puts!(t, "Spectating "); puts!(t, ui.names[spectating]); puts!(t, "  (SPACE: next)")
            draw_text(ren, ui.small, t, W / 2, by + 166u, GREY; align = 0.5f0)
        end
    end
    draw_text(ren, ui.medium, "ENTER: play again     ESC: title", W / 2, by + bh - 38u, WHITE; align = 0.5f0)
end

end

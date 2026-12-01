module SuperIntelligenceRoyale

const ROOT = normpath(joinpath(@__DIR__, ".."))
const ASSETS = joinpath(ROOT, "assets")
const DATA_DIR = joinpath(ASSETS, "data")
const MAPS_DIR = joinpath(ROOT, "maps")

include("Data/Data.jl")
include("Sim/Sim.jl")
include("AI/AI.jl")

using .Data, .Sim, .AI

map_files() = sort(filter(f -> endswith(f, ".json"), readdir(MAPS_DIR; join = true)))

"""A match: the simulated world plus the bot brains that drive every player but the human (index 1)."""
mutable struct Match
    world::Sim.World
    brains::AI.Brains
    mapIndex::Int
    seed::Int
end

function new_match(data::Data.GameData; mapIndex = 1, seed = 1, nplayers = 80)
    files = map_files()
    w = Sim.load_world(data, files[mod1(mapIndex, length(files))]; nplayers = nplayers, seed = seed)
    br = AI.Brains(nplayers)
    AI.reset_brains!(br, w)
    Match(w, br, mapIndex, seed)
end

"""One fixed 25 ms step: bots decide, then the world advances."""
function step!(m::Match)
    AI.update!(m.brains, m.world)
    Sim.tick!(m.world)
    nothing
end

include("Render/Render.jl")
include("Audio/Audio.jl")
include("Input/Input.jl")
include("UI/UI.jl")
include("Game.jl")

using .GameApp: run_game
export run_game

end

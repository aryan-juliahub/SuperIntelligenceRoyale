# SuperIntelligenceRoyale: offline battle royale (built on suroi), one human against 79 bots.
#   julia --project=. --gcthreads=1 run.jl [--autoplay] [--shots] [--perf SECS] [--seed N] [--map N] [--mute] [--no-vsync] [--size 1280x720]
using SuperIntelligenceRoyale
GC.gc()
SuperIntelligenceRoyale.run_game(ARGS)

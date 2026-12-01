using Test
using SuperIntelligenceRoyale
const S = SuperIntelligenceRoyale
const D = S.Data
const Sim = S.Sim

steps!(m, n) = (for _ in 1:n; S.step!(m); end; nothing)

@testset "SuperIntelligenceRoyale" begin
    data = D.load_data(S.DATA_DIR)

    @testset "data loading" begin
        @test length(data.guns) > 50
        @test count(g -> g.lootable, data.guns) > 30
        g19 = data.guns[data.gunIndex["g19"]]
        @test g19.capacity == 15 && g19.damage == 13 && g19.fireMode == D.FIRE_SINGLE
        @test data.ammos[g19.ammo].id == "9mm"
        ak = data.guns[data.gunIndex["ak47"]]
        @test ak.fireMode == D.FIRE_AUTO
        @test data.fists.damage == 20
        @test haskey(data.tableIndex, "ground_loot") && haskey(data.tableIndex, "regular_crate")
        crate = data.obstacleInfos[data.obstacleInfoIndex["regular_crate"]]
        @test crate.lootTable != 0
        @test length(data.gasStages) > 5
        @test data.playerRadius == 2.25 && data.baseSpeed == 0.03
        @test length(S.map_files()) >= 1
    end

    @testset "world and loot" begin
        m = S.new_match(data; mapIndex = 1, seed = 3)
        w = m.world
        @test w.alive == 80
        @test count(w.loot.alive) > 20
        @test any(k -> w.loot.alive[k] && w.loot.kind[k] == D.LOOT_GUN, 1:w.lootHw)
        # breaking a crate spawns loot from its table
        o = first(w.lootObs)
        n0 = count(w.loot.alive)
        for _ in 1:20; Sim.damage_obstacle!(w, o, 50.0); end
        @test !w.obsAlive[o]
        # pickup: a gun goes to slot 1, ammo into reserves, then reload fills the magazine
        pl = w.pl
        k = Sim.add_loot!(w, D.LOOT_GUN, Int32(data.gunIndex["ak47"]), Int32(1), pl.x[1], pl.y[1])
        Sim.pickup!(w, 1, k)
        @test pl.gun[1, 1] == data.gunIndex["ak47"] && pl.active[1] == 1
        a = data.guns[pl.gun[1, 1]].ammo
        k = Sim.add_loot!(w, D.LOOT_AMMO, Int32(a), Int32(90), pl.x[1], pl.y[1])
        Sim.pickup!(w, 1, k)
        @test pl.ammo[a, 1] == 90
        for _ in 1:200
            pl.isBot[1] = false
            Sim.tick!(w)
            pl.health[1] = 100
        end
        @test pl.mag[1, 1] == data.guns[pl.gun[1, 1]].capacity
    end

    @testset "headless match reaches one survivor" begin
        for seed in (1, 2)
            m = S.new_match(data; mapIndex = seed, seed = seed)
            w = m.world
            w.pl.isBot[1] = true          # the human slot is driven by a bot here
            while !w.over && w.tick < 40 * 60 * 20
                S.step!(m)
            end
            @test w.over
            @test w.alive == 1 && w.winner != 0 && w.pl.alive[w.winner]
            @test w.shots > 100 && w.hits > 20
            println("seed $seed: winner $(w.winner) after $(round(w.now / 60000; digits = 1)) min, $(w.shots) shots")
        end
    end

    @testset "zero allocation per tick" begin
        m = S.new_match(data; mapIndex = 2, seed = 5)
        w = m.world
        w.pl.isBot[1] = true
        for _ in 1:400; S.step!(m); end
        @test (@allocated S.step!(m)) == 0
        steps!(m, 1); total = @allocated steps!(m, 400)
        @test total == 0
        # combat-heavy window: everyone armed
        for i in 1:w.n
            w.pl.gun[1, i] = data.gunIndex["ak47"]; w.pl.active[i] = 1
            w.pl.ammo[data.guns[data.gunIndex["ak47"]].ammo, i] = 500
        end
        for _ in 1:200; S.step!(m); end
        steps!(m, 1); total = @allocated steps!(m, 400)
        @test total == 0
    end
end

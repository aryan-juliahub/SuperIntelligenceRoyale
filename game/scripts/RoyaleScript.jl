module RoyaleScriptModule
    using JulGame
    import SuperIntelligenceRoyale

    mutable struct RoyaleScript
        parent
        app::Union{Nothing,SuperIntelligenceRoyale.GameApp.App}
        RoyaleScript() = new(nothing, nothing)
    end

    JulGame.initialize(this::RoyaleScript) = (this.app = SuperIntelligenceRoyale.GameApp.init_app(JulGame.Renderer::Ptr{JulGame.SDL2.SDL_Renderer}))
    JulGame.update(this::RoyaleScript, deltaTime) = SuperIntelligenceRoyale.GameApp.frame!(this.app)
end

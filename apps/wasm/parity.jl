include("../strata/viewer.jl")
app = App()
while app.time < 5
    tick!(app, 0.02)
end
println(app.time, " ", mean_temperature(app.studios[1].sim), " ", mean_temperature(app.studios[2].sim))

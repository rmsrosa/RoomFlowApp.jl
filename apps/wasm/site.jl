# Copy the page and its scripts to dist/, with the version in Project.toml.
# After a change in these files only: julia apps/wasm/site.jl
let out = joinpath(@__DIR__, "dist")
    project = read(joinpath(@__DIR__, "../../Project.toml"), String)
    version = match(r"^version = \"(.+)\"$"m, project)[1]
    mkpath(out)
    for file in ("host.js", "worker.js")
        cp(joinpath(@__DIR__, file), joinpath(out, file); force=true)
    end
    page = read(joinpath(@__DIR__, "index.html"), String)
    write(joinpath(out, "index.html"), replace(page, "{{version}}" => "v" * version))
end

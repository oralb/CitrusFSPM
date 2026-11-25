using SHA, TOML

root = normpath(joinpath(@__DIR__, "..", ".."))
pins = TOML.parsefile(joinpath(root, "data", "inputs.toml"))["sha256"]
for path in sort!(collect(keys(pins)))
    source = joinpath(root, path)
    isfile(source) || error("Missing release input $path. See data/README.md.")
    bytes2hex(open(sha256, source)) == pins[path] || error("Incorrect SHA-256 for $path")
end
println("Verified ", length(pins), " pinned release input files.")

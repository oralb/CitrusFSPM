# Verify tracked model, complete input series and release documentation after copying.
using SHA
root=normpath(joinpath(@__DIR__,".."))
lines=readlines(joinpath(root,"SHA256SUMS"))
for line in lines
    digest,relative=split(line,"  ";limit=2)
    path=joinpath(root,relative)
    isfile(path) || error("Missing release file: $relative")
    bytes2hex(open(sha256,path))==digest || error("Checksum mismatch: $relative")
end
println("Verified ",length(lines)," release files.")

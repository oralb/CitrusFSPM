module Phase1Checkpoint
using Serialization, SHA, TOML
export save_checkpoint, load_checkpoint, open_checkpoint_streams, source_identity

sha(path)=bytes2hex(sha256(read(path)))

"Exact runtime-source/config identity; independent of the output location."
function source_identity(root, paths;days,nrays,start_hour::Int=0,end_hour::Int=0,hourly_window::Bool=false)
    files=Dict(relpath(p,root)=>sha(p) for p in sort!(unique!(collect(paths))))
    identity=Dict{String,Any}("schema"=>1,"julia_version"=>string(VERSION),"duration_days"=>days,
         "rays_per_band"=>nrays,"source_sha256"=>files)
    if hourly_window || start_hour!=0 || end_hour!=0
        0<=start_hour<=23 && 0<=end_hour<=23 || error("window hours must be in 0:23")
        identity["hour_window"]=Dict{String,Any}("start_hour"=>start_hour,"end_hour"=>end_hour)
    end
    identity
end

"Initialization is elapsed zero; later accepted calendar midnights retain the origin offset."
checkpoint_time_h(day,identity)=day==0 ? 0 : 24day-get(get(identity,"hour_window",Dict()),"start_hour",0)

"Save initial state or an accepted calendar midnight; preserve the prior checkpoint atomically."
function save_checkpoint(out,payload,identity,streams)
    day=payload.completed_days
    payload.plant.state.time_h==checkpoint_time_h(day,identity) || error("checkpoint physical clock is not the accepted day endpoint")
    folder=joinpath(out,"checkpoints");mkpath(folder)
    offsets=Dict{String,Int}()
    for (name,io) in streams;flush(io);offsets[name]=position(io);end
    name="state_"*lpad(string(day),5,'0')*".jls";path=joinpath(folder,name)
    open(path*".tmp","w") do io;serialize(io,payload);end
    mv(path*".tmp",path;force=true)
    receipt=Dict("schema"=>1,"completed_days"=>day,"physical_time_h"=>payload.plant.state.time_h,
        "file"=>name,"sha256"=>sha(path),"identity"=>identity,"stream_offsets"=>offsets)
    pointer=joinpath(folder,"latest.toml")
    previous=isfile(pointer) ? TOML.parsefile(pointer)["file"] : ""
    if isfile(pointer);cp(pointer,joinpath(folder,"previous.toml");force=true);end
    open(pointer*".tmp","w") do io;TOML.print(io,receipt;sorted=true);end
    mv(pointer*".tmp",pointer;force=true)
    # Two generations suffice for interrupted writes; historical completed runs are untouched.
    for f in readdir(folder)
        startswith(f,"state_") && endswith(f,".jls") && !(f in (name,previous)) && rm(joinpath(folder,f))
    end
    receipt
end

function load_checkpoint(out,identity)
    isfile(joinpath(out,"run_receipt.toml")) && error("completed runs are immutable; cannot resume")
    isfile(joinpath(out,"frost_terminal.toml")) && error("the root system died; the frost endpoint is final")
    pointer=joinpath(out,"checkpoints","latest.toml")
    isfile(pointer) || error("no accepted daily checkpoint exists")
    receipt=TOML.parsefile(pointer)
    receipt["schema"]==1 && receipt["identity"]==identity ||
        error("checkpoint source/configuration/runtime/horizon/ray identity mismatch")
    path=joinpath(dirname(pointer),receipt["file"])
    sha(path)==receipt["sha256"] || error("checkpoint content hash mismatch")
    payload=deserialize(path)
    payload.completed_days==receipt["completed_days"] &&
        payload.plant.state.time_h==receipt["physical_time_h"]==checkpoint_time_h(payload.completed_days,identity) ||
        error("checkpoint physical clock mismatch")
    (payload=payload,receipt=receipt)
end

"Discard only stream bytes after the committed checkpoint before appending."
function open_checkpoint_streams(out,names;receipt=nothing)
    # Verify all streams before truncating any of them.
    if !isnothing(receipt)
        for name in names
            path=joinpath(out,name);offset=receipt["stream_offsets"][name]
            isfile(path) && filesize(path)>=offset || error("checkpoint stream missing/truncated: $name")
        end
    end
    streams=Dict{String,IOStream}()
    for name in names
        io=open(joinpath(out,name),isnothing(receipt) ? "w+" : "r+")
        if !isnothing(receipt)
            offset=receipt["stream_offsets"][name];truncate(io,offset);seek(io,offset)
        end
        streams[name]=io
    end
    streams
end
end

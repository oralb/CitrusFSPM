module FruitAppearance

using Dates, TOML

export FruitColourCurve, FruitColourClock, fruit_dafb, colour_at_dafb,
       colour_at_elapsed, colour_at_calendar, load_colour_profile

function finite_number(value, name)
    value isa Real && !(value isa Bool) || throw(ArgumentError("$name requires a finite real number"))
    result=Float64(value)
    isfinite(result) || throw(ArgumentError("$name requires a finite real number"))
    result
end

function explicit_text(value, name)
    value isa AbstractString && !isempty(strip(value)) || throw(ArgumentError("$name requires nonempty explicit text"))
    String(value)
end

function field(record, key::Symbol)
    record isa NamedTuple && haskey(record,key) && return getproperty(record,key)
    if record isa AbstractDict
        haskey(record,key) && return record[key]
        haskey(record,String(key)) && return record[String(key)]
    end
    throw(ArgumentError("record requires explicit $key"))
end

function source_record(source)
    source isa NamedTuple || source isa AbstractDict || throw(ArgumentError("source requires explicit metadata"))
    result=Dict{String,Any}(String(k)=>deepcopy(v) for (k,v) in pairs(source))
    result["id"]=explicit_text(get(result,"id",nothing),"source id")
    get(result,"reference_stage",nothing)=="full_bloom" || throw(ArgumentError(
        "DAFB requires explicit source reference_stage=full_bloom; do not silently relabel DAA"))
    result
end

"""Source-specific CCI observations and a separate illustrative display palette.

`points` supplies explicit `(dafb, cci)` records in strictly increasing DAFB.
CCI itself need not be monotonic. `palette` supplies strictly increasing CCI
stops and three integer RGB bytes per stop. The palette is not measured RGB.
Its channels are interpolated in display sRGB-byte space (not CIELAB or linear
light). No growth, pigment mass, optical spectrum, or hormone state is changed.
"""
struct FruitColourCurve
    dafb::Vector{Float64}
    cci::Vector{Float64}
    palette_cci::Vector{Float64}
    palette_rgb::Vector{NTuple{3,Int}}
    source::Dict{String,Any}
    palette_description::String
    function FruitColourCurve(;points,palette,source,palette_description)
        raw=collect(points); stops=collect(palette)
        length(raw)>=2 || throw(ArgumentError("at least two explicit DAFB observations required"))
        length(stops)>=2 || throw(ArgumentError("at least two explicit illustrative palette stops required"))
        day=[finite_number(field(p,:dafb),"DAFB") for p in raw]
        value=[finite_number(field(p,:cci),"CCI") for p in raw]
        all(>=(0.),day) || throw(ArgumentError("observed DAFB must be nonnegative"))
        all(>(0.),diff(day)) || throw(ArgumentError("DAFB observations must be strictly increasing without duplicates"))
        all(isfinite,diff(day)) || throw(ArgumentError("DAFB interval widths must be finite"))
        colour_index=[finite_number(field(p,:cci),"palette CCI") for p in stops]
        all(>(0.),diff(colour_index)) || throw(ArgumentError("palette CCI stops must be strictly increasing"))
        all(isfinite,diff(colour_index)) || throw(ArgumentError("palette interval widths must be finite"))
        rgb=NTuple{3,Int}[]
        for p in stops
            channels=collect(field(p,:rgb))
            length(channels)==3 && all(x->x isa Integer && !(x isa Bool) && 0<=x<=255,channels) ||
                throw(ArgumentError("palette RGB requires three integer bytes in0:255"))
            push!(rgb,Tuple(Int.(channels)))
        end
        new(day,value,colour_index,rgb,source_record(source),
            explicit_text(palette_description,"illustrative palette description"))
    end
end

"""An explicit full-bloom origin independent of Fishman/planting elapsed age.

Choose either `full_bloom_elapsed_h` on the caller's elapsed-time axis or
`full_bloom_at::DateTime` on one shared calendar/time-zone basis. Both omitted
means unknown, not day0. A negative elapsed full-bloom origin is valid when
flowering preceded the caller's time0. No planting/fruit birth date is inferred.
"""
struct FruitColourClock
    full_bloom_elapsed_h::Union{Nothing,Float64}
    full_bloom_at::Union{Nothing,DateTime}
    provenance::String
    function FruitColourClock(;full_bloom_elapsed_h=nothing,full_bloom_at=nothing,provenance)
        isnothing(full_bloom_at) || full_bloom_at isa DateTime || throw(ArgumentError("full_bloom_at requires DateTime or nothing"))
        isnothing(full_bloom_elapsed_h) || isnothing(full_bloom_at) || throw(ArgumentError("choose one explicit clock axis"))
        elapsed=isnothing(full_bloom_elapsed_h) ? nothing : finite_number(full_bloom_elapsed_h,"full-bloom elapsed origin")
        new(elapsed,full_bloom_at,explicit_text(provenance,"clock provenance"))
    end
end

function day_result(hours,clock)
    isnothing(hours) && return (dafb=missing,status=:unknown_full_bloom,provenance=clock.provenance)
    isfinite(hours) || throw(ArgumentError("full-bloom elapsed difference is nonfinite"))
    hours<0 && return (dafb=missing,status=:not_yet_bloomed,provenance=clock.provenance)
    (dafb=hours/24,status=:known,provenance=clock.provenance)
end

function fruit_dafb(clock::FruitColourClock,elapsed_h::Real)
    elapsed=finite_number(elapsed_h,"elapsed time")
    elapsed>=0 || throw(ArgumentError("accepted elapsed time must be nonnegative"))
    isnothing(clock.full_bloom_at) || throw(ArgumentError("calendar clock requires a DateTime query"))
    hours=isnothing(clock.full_bloom_elapsed_h) ? nothing : elapsed-clock.full_bloom_elapsed_h
    day_result(hours,clock)
end

function fruit_dafb(clock::FruitColourClock,at::DateTime)
    isnothing(clock.full_bloom_elapsed_h) || throw(ArgumentError("elapsed clock requires an elapsed-hour query"))
    hours=isnothing(clock.full_bloom_at) ? nothing : Dates.value(at-clock.full_bloom_at)/3_600_000
    day_result(hours,clock)
end

function interval(x,knots)
    x<first(knots) && return (1,1,0.,:held_below_domain)
    x>last(knots) && return (length(knots),length(knots),0.,:held_above_domain)
    j=searchsortedfirst(knots,x)
    knots[j]==x && return (j,j,0.,:source_knot)
    i=j-1
    (i,j,(x-knots[i])/(knots[j]-knots[i]),:interpolated)
end

function unavailable(curve,status)
    (dafb=missing,cci=missing,rgb=missing,hex=missing,status=status,
     domain_status=:unavailable,out_of_domain=false,palette_status=:unavailable,
     source=deepcopy(curve.source),palette_description=curve.palette_description)
end

"""Evaluate CCI by piecewise linear interpolation; hold and flag domain ends.

DAFB<0 returns not_yet_bloomed. A positive age earlier/later than the observed
domain holds that endpoint with an explicit flag; no maturity extrapolation is
claimed. RGB is a separate illustrative palette and rounded half-up to bytes.
"""
function colour_at_dafb(curve::FruitColourCurve,dafb::Real)
    day=finite_number(dafb,"DAFB")
    day<0 && return unavailable(curve,:not_yet_bloomed)
    i,j,w,domain=interval(day,curve.dafb)
    cci=(1-w)*curve.cci[i]+w*curve.cci[j]
    a,b,q,palette_status=interval(cci,curve.palette_cci)
    rgb=ntuple(k->floor(Int,(1-q)*curve.palette_rgb[a][k]+q*curve.palette_rgb[b][k]+0.5),3)
    hex="#"*join(string(x;base=16,pad=2) for x in rgb)
    (dafb=day,cci=cci,rgb=rgb,hex=hex,status=:available,domain_status=domain,
     out_of_domain=domain in (:held_below_domain,:held_above_domain),
     palette_status=palette_status,source=deepcopy(curve.source),
     palette_description=curve.palette_description)
end

function colour_at_elapsed(curve::FruitColourCurve,clock::FruitColourClock,elapsed_h::Real)
    day=fruit_dafb(clock,elapsed_h)
    day.status==:known ? merge(colour_at_dafb(curve,day.dafb),(clock_provenance=day.provenance,)) :
        merge(unavailable(curve,day.status),(clock_provenance=day.provenance,))
end

function colour_at_calendar(curve::FruitColourCurve,clock::FruitColourClock,at::DateTime)
    day=fruit_dafb(clock,at)
    day.status==:known ? merge(colour_at_dafb(curve,day.dafb),(clock_provenance=day.provenance,)) :
        merge(unavailable(curve,day.status),(clock_provenance=day.provenance,))
end

"""Read source `points`, illustrative `palette`, `source` and `display` from TOML.

Returns `(curve,clock,metadata)`. A clock record is optional and absence returns
`nothing`, not an invented origin. `[clock]` may declare full_bloom_elapsed_h or
an ISO DateTime full_bloom_at plus explicit provenance. No external dependency.
"""
function load_colour_profile(path::AbstractString)
    config=TOML.parsefile(path)
    curve=FruitColourCurve(points=field(config,:points),palette=field(config,:palette),
        source=field(config,:source),palette_description=field(field(config,:display),:palette_description))
    raw=get(config,"clock",nothing)
    clock=if isnothing(raw)
        nothing
    else
        date=get(raw,"full_bloom_at",nothing)
        date=isnothing(date) || date isa DateTime ? date : DateTime(date)
        FruitColourClock(full_bloom_elapsed_h=get(raw,"full_bloom_elapsed_h",nothing),
            full_bloom_at=date,provenance=field(raw,:provenance))
    end
    (curve=curve,clock=clock,metadata=deepcopy(config))
end

end

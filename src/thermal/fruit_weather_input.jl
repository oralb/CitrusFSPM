module FruitWeatherInput

using Dates

const FIELDS = (:global_W_m2, :diffuse_W_m2, :up_sw_W_m2, :down_lw_W_m2, :up_lw_W_m2, :wind_2m_m_s)

"Read physical forcing once and check every requested crop hour before planting."
function read_weather(path; period=nothing)
    rows = Dict{DateTime,NamedTuple}()
    open(path) do io
        header = split(strip(readline(io)), ',')
        first(header) == "timestamp_kst" && allunique(header) || error("Invalid fruit weather header in $path")
        indices = map(FIELDS) do name
            i=findfirst(==(string(name)),header)
            isnothing(i) && error("Missing fruit weather column $name in $path")
            i
        end
        for line in eachline(io)
            cells = split(line, ',')
            stamp = DateTime(first(cells))
            if !isnothing(period) && !(period.start_timestamp <= stamp < period.end_timestamp)
                continue
            end
            haskey(rows, stamp) && error("Repeated fruit weather at $stamp KST")
            length(cells)==length(header) || error("Incomplete fruit weather row at $stamp KST")
            values = NamedTuple{FIELDS}(map(i->parse(Float64,cells[i]),indices))
            all(x -> isfinite(x) && x >= 0, values) &&
                values.diffuse_W_m2 <= values.global_W_m2 + 1e-6 &&
                values.down_lw_W_m2 > 0 && values.up_lw_W_m2 > 0 ||
                error("Invalid fruit radiation or wind at $stamp KST")
            rows[stamp] = values
        end
    end
    if !isnothing(period)
        for t in period.start_timestamp:Hour(1):period.end_timestamp-Hour(1)
            haskey(rows,t) || error("Fruit weather has no record for $t KST in $path")
        end
    end
    rows
end

end

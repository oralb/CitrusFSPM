# Tiny artificial streams exercise the output contract without integrating a crop.
using Test, Dates, SHA
include(joinpath(@__DIR__, "../src/results/database.jl"))

function result_fixture(dir)
    t = DateTime(2016, 5, 12, 5)
    stop = t + Hour(1)
    write(joinpath(dir, "clock_hourly.csv"),
          "interval_start_kst,interval_end_kst,time_h,organ_count,fruit_count\n$t,$stop,120,1,0\n")
    write(joinpath(dir, "organ_hourly.csv"), "interval_start_kst,organ_id,kind,sugar_c_g\n$t,51,leaf,0\n")
    write(joinpath(dir, "organ_frost_hourly.csv"),
          "timestamp_kst,kind,organ_id,temperature_C,assessment\n" *
          "$t,root,1,,missing_tissue_temperature\n$stop,root,1,-4,outside_accepted_clock\n")
    write(joinpath(dir, "canopy_fruit_surface.csv"), "timestamp_kst,fruit_id,cell_id,temperature_C\n")
    write(joinpath(dir, "hourly_balance.csv"), "time_h,total_c_g\n119,1.2\n120,1.3\n")
    write(joinpath(dir, "pipeline_options.toml"), "light_backend_requested=\"auto\"\nlight_backend_selected=\"cpu\"\n")
    return joinpath(dir, "results.sqlite"), t, stop
end

@testset "Accepted hours, missing observations and atomic replacement" begin
    mktempdir() do dir
        target, _, _ = result_fixture(dir)
        CitrusResults.build(dir, target; status="STOPPED_WITH_ERROR")
        CitrusResults.withdb(target; readonly=true) do db
            @test CitrusResults.query(db, "SELECT hour_id,time_h,total_c_g FROM hourly_balance") == [[1,120,1.3]]
            @test CitrusResults.query(db, "SELECT temperature_C FROM organ_frost_hourly") == [[nothing]]
            @test CitrusResults.query(db, "SELECT sugar_c_g FROM organ_hourly") == [[0]]
            @test CitrusResults.scalar(db, "SELECT count(*) FROM fruit_exchange_hourly") == 0
            @test CitrusResults.scalar(db, "SELECT value FROM run_info WHERE key='status'") == "STOPPED_WITH_ERROR"
            @test CitrusResults.scalar(db, "PRAGMA integrity_check") == "ok"
        end
        before = open(sha256, target)
        write(joinpath(dir, "organ_hourly.csv"), "interval_start_kst,organ_id\n")
        @test_throws ErrorException CitrusResults.build(dir, target; status="STOPPED_WITH_ERROR")
        @test open(sha256, target) == before
    end
end

@testset "End-labelled surface cells and duplicate organ IDs" begin
    mktempdir() do dir
        target, t, stop = result_fixture(dir)
        write(joinpath(dir, "canopy_fruit_surface.csv"),
              "timestamp_kst,fruit_id,cell_id,temperature_C\n$t,3,1,5\n$stop,3,1,9\n")
        CitrusResults.build(dir, target; status="STOPPED_WITH_ERROR")
        CitrusResults.withdb(target; readonly=true) do db
            @test CitrusResults.query(db, "SELECT hour_id,temperature_C FROM canopy_fruit_surface") == [[1,9]]
        end
        before = open(sha256, target)
        write(joinpath(dir, "organ_hourly.csv"), "interval_start_kst,organ_id,kind\n$t,51,leaf\n$t,51,leaf\n")
        @test_throws ErrorException CitrusResults.build(dir, target; status="STOPPED_WITH_ERROR")
        @test open(sha256, target) == before
    end
end

@testset "Frost replay clock and portable example paths" begin
    mktempdir() do temporary
        trial = realpath(temporary)
        dir = mkdir(joinpath(trial, "work"))
        target = joinpath(trial, "results.sqlite")
        t = DateTime(2016, 1, 31, 23)
        table = joinpath(@__DIR__, "../evidence/frost_response.toml")
        digest = bytes2hex(open(sha256, table))
        write(joinpath(dir, "frost_receipt.toml"),
              "start_kst=\"$t\"\nlast_kst=\"$(t + Hour(1))\"\ntable_sha256=\"$digest\"\n")
        write(joinpath(dir, "requested_options.toml"), "weather=\"$trial/weather.csv\"\n")
        CitrusResults.build(dir, target; public_example=true)
        CitrusResults.withdb(target; readonly=true) do db
            @test CitrusResults.scalar(db, "SELECT value FROM run_info WHERE key='status'") == "FROST_EXPOSURE_REPLAY"
            @test CitrusResults.scalar(db, "SELECT count(*) FROM hours") == 2
            @test CitrusResults.scalar(db, "SELECT max(interval_end_kst) FROM hours") == string(t + Hour(2))
            sql = "SELECT content FROM documents WHERE path='run/requested_options.toml'"
            @test CitrusResults.scalar(db, sql) == "weather=\"trial/weather.csv\"\n"
        end
    end
end

@testset "Retain frost streams unless the saved replay is complete and safe" begin
    for case in (:success, :viewer, :rows, :receipt, :invalid, :stopped, :csv_link, :db_link)
        @testset "$case" begin
            mktempdir() do tmp
                dir = mkdir(joinpath(tmp, "replay"))
                source = joinpath(tmp, "exposure.csv")
                csv = joinpath(dir, "organ_frost_hourly.csv")
                receipt = joinpath(dir, "frost_receipt.toml")
                target = joinpath(dir, "results.sqlite")
                t = DateTime(2016, 1, 25, 5)
                digest(path) = bytes2hex(open(sha256, path))
                table = joinpath(@__DIR__, "../evidence/frost_response.toml")
                write(source, "timestamp_kst,kind,organ_id,temperature_C,temperature_source\n$t,leaf,1,2,fixture\n")
                write(csv, "timestamp_kst,kind,organ_id,temperature_C,assessment\n$t,leaf,1,2,above_freezing\n")
                write(joinpath(dir, "requested_options.toml"), "frost-replay='$source'\nfrost-mode='january'\n")
                write(receipt, """
                    mode = "january"
                    seed = 1
                    start_kst = "$t"
                    last_kst = "$t"
                    source_sha256 = "$(digest(source))"
                    table_sha256 = "$(digest(table))"
                    [assessments]
                    above_freezing = 1
                    """)
                status = case == :stopped ? "STOPPED_AT_ACCEPTED_CHECKPOINT" : nothing
                CitrusResults.build(dir, target; status)
                case == :rows && open(io -> println(io, "$t,leaf,2,2,above_freezing"), csv, "a")
                case == :receipt && write(receipt, replace(read(receipt, String), "seed = 1" => "seed = 2"))
                case == :invalid && write(target, "invalid SQLite file")
                if case in (:csv_link, :db_link)
                    path = case == :csv_link ? csv : target
                    symlink(mv(path, joinpath(tmp, "external")), path)
                end
                snapshot() = Dict(f => (islink(f), digest(f)) for f in readdir(dir; join=true))
                before = snapshot()
                if case == :success
                    @test CitrusResults.compact_run!(dir, dir)
                    @test readdir(dir) == ["results.sqlite"]
                    @test digest(target) == last(before[target])
                else
                    @test_logs (:warn, r"SQLite cleanup") @test !CitrusResults.compact_run!(dir, dir; viewer=case == :viewer)
                    @test snapshot() == before
                end
            end
        end
    end
end

@testset "Completed canopy keeps native files until all records match" begin
    mktempdir() do dest
        dir = mkdir(joinpath(dest,"work"))
        target = joinpath(dest,"results.sqlite")
        _, t, stop = result_fixture(dir)
        write(joinpath(dir,"hourly_balance.csv"), "time_h,total_c_g\n120,1.3\n")
        write(joinpath(dir,"organ_frost_hourly.csv"), "timestamp_kst,kind,organ_id\n$t,root,1\n")
        write(joinpath(dir,"forcing.csv"), "interval_start_kst,air_temperature_C\n$t,15\n")
        write(joinpath(dir,"daily.csv"), "date,total_c_g\n$(Date(t)),1.3\n")
        write(joinpath(dir,"source_inputs.json"), "{}")
        for name in ("geometry_intervals.jsonl","scene_frames.jsonl")
            write(joinpath(dir,name), """{"time_h":120,"timestamp_kst":"$t"}\n""")
        end
        write(joinpath(dir,"requested_options.toml"), "days=1\n")
        write(joinpath(dir,"run_receipt.toml"), """
            status = "COMPLETE_PHASE1_COUPLED_REFERENCE"
            start_date = "$(Date(t))"
            end_date = "$(Date(stop))"
            start_datetime_kst = "$t"
            end_datetime_exclusive_kst = "$stop"
            duration_h = 1
            """)
        CitrusResults.build(dir,target)
        original = open(sha256,target)
        balance = joinpath(dir,"hourly_balance.csv")
        saved = read(balance,String)
        write(balance, replace(saved,"1.3"=>"9.3"))
        @test_logs (:warn, r"SQLite cleanup") @test !CitrusResults.compact_run!(dir,dest)
        @test isfile(joinpath(dir,"run_receipt.toml"))
        write(balance,saved)
        for marker in ("trial_start.toml","failure.txt","frost_terminal.toml","user-notes.txt")
            path = joinpath(dir,marker)
            write(path,"retained")
            @test_logs (:warn, r"SQLite cleanup") @test !CitrusResults.compact_run!(dir,dest)
            @test isfile(path) && isfile(balance)
            rm(path)
        end
        @test CitrusResults.compact_run!(dir,dest)
        @test readdir(dest)==["results.sqlite"] && open(sha256,target)==original
    end
end

@testset "Offline canopy explorer assembly" begin
    page = CitrusResults.render_viewer()
    @test !occursin(r"<(?:script[^>]*\bsrc=|link[^>]*\bhref=)"i, page)
    @test !occursin(r"__(?:CSS|RESULT_CLIENT|SQLITE_ASSETS|LICENSES)__", page)
    @test occursin("Open simulation file", page)
    @test occursin("wa-sqlite.wasm", page)
    @test occursin("Compare fruit runs", page)
    @test occursin("Save selection", page)
    assets = joinpath(@__DIR__, "..", "src", "viewer")
    for name in ("assets/THREE_LICENSE.txt", "assets/three-r180.bundle.js", "database/vendor/LICENSE",
                 "database/source.js", "database/records.js", "database/plot.js", "database/canopy.js",
                 "database/tables.js", "database/matrix.js", "database/client.js", "database/viewer.css", "database/matrix.css")
        @test occursin(read(joinpath(assets,name), String),page)
    end
    mktempdir() do tmp
        file, _, _ = result_fixture(tmp)
        CitrusResults.build(tmp,file;status="STOPPED_WITH_ERROR")
        out = joinpath(tmp,"viewer")
        before = open(sha256,file)
        CitrusResults.from_database(file,out)
        @test open(sha256,file) == before
        @test read(joinpath(out,"index.html"),String) == page
        @test CitrusResults.jread(joinpath(out,"viewer_receipt.json"))["index_sha256"] == bytes2hex(sha256(page))
        @test_throws ErrorException CitrusResults.from_database(file,out)
    end
end

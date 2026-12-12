# These six SHA-256 values come from the original bearing trial's prepare-only outputs.
using Test, Dates, SHA, TOML
include(joinpath(@__DIR__, "../scenarios/namwon_rind_trial.jl"))

@testset "Namwon bearing trial inputs" begin
    if isfile(NamwonRindTrial.AIR)
        mktempdir() do dir
            output = joinpath(dir, "bearing trial")
            NamwonRindTrial.main([output, "--design", "bearing", "--prepare-only"])
            inputs = joinpath(output, "inputs")
            expected = Dict(
                "irrigation_0mm_051204.csv"  => "16a927e1f9ddabf4ae1038018896d1d3ca4cf49648ee1d6906219d993b2a3566",
                "irrigation_22mm_051204.csv" => "55913989a510c01921981fd81c81ee18fa50e5575d74b2cb2b94146fe24cba86",
                "irrigation_72mm_051204.csv" => "b4d801cb22e979081ab5be9e7f49ec2bc966b8bc4a688c03ec60bcfe2ff3a642",
                "sheltered_weather.csv"      => "8eb3e24773ab62b7b007024ed355569fc2f5413410c1e00b3171ecd7ed94fa10",
                "soil_0.250.toml"            => "1789a7a74930cd61b44db9f49fdd5a18163a83d2edf7bed76a9b86bfecff6202",
                "soil_0.330.toml"            => "0233f8a6fc19483fb92d3047688e63938396856dc8976ba0de0a24602415fa71",
            )
            @test readdir(output) == ["inputs"]
            @test Set(readdir(inputs)) == Set(keys(expected))
            for (name, digest) in expected
                @test bytes2hex(open(sha256, joinpath(inputs, name))) == digest
            end
            original = TOML.parsefile(NamwonRindTrial.SOIL)["soils"]
            for (name, theta) in (("soil_0.250.toml", 0.250), ("soil_0.330.toml", 0.330))
                soils = TOML.parsefile(joinpath(inputs, name))["soils"]
                @test soils["volcanic"]["initial_theta"] == theta
                @test soils["nonvolcanic"] == original["nonvolcanic"]
            end
            @test countlines(joinpath(inputs, "irrigation_0mm_051204.csv")) == 1
            for dose in (22, 72)
                rows = readlines(joinpath(inputs, "irrigation_$(dose)mm_051204.csv"))[2:end]
                @test rows == [string(DateTime(2016, 5, 12, h), ',', dose / 8) for h in 4:11]
            end
            @test countlines(joinpath(inputs, "sheltered_weather.csv")) == 500 * 24 + 1
        end
    else
        @test_skip isfile(NamwonRindTrial.AIR) # Full weather is an optional distribution input.
    end
end

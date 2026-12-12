# Embed the upstream JavaScript worker and WebAssembly engine for offline use.
# Keep the pinned assets intact so existing SQLite files remain readable.
function render_viewer()
    assets = joinpath(ROOT,"src","viewer","database")
    readasset(name) = read(joinpath(assets,name),String)
    vendor(name) = readasset(joinpath("vendor",name))
    constants = vendor("sqlite-constants.js")
    names = [m[1] for m in eachmatch(r"^export const (\w+)\s*="m, constants)]
    isempty(names) && error("No SQLite constants found in the pinned viewer assets")
    constants = replace(constants, "export const " => "const ")
    function namespace(file, aliases, exports)
        js = replace(vendor(file), r"^(?:import .+|export \* .+);$"m => "")
        js = replace(js, r"^export (class|function|const) "m => s"\1 ")
        "(()=>{" * aliases * "\n" * js * "\nreturn {" * exports * "};})()"
    end
    engine = replace(vendor("wa-sqlite.mjs"), "import.meta.url"=>"self.location.href",
                     "export default Module;"=>"")
    worker = join(["const SQLiteConstants=(()=>{",constants,
        "return {" * join(names,",") * "};})();",
        "const API=" * namespace("sqlite-api.js","const SQLite=SQLiteConstants;","Factory,SQLiteError") * ";",
        "const VFS=" * namespace("VFS.js","const VFS=SQLiteConstants;","...VFS,Base") * ";",
        engine,readasset("worker.js")], "\n")
    wasm = read(joinpath(assets,"vendor","wa-sqlite.wasm"))
    files = "{\"worker.js\":\"" * base64encode(worker) *
            "\",\"wa-sqlite.wasm\":\"" * base64encode(wasm) * "\"}"
    replace(readasset("panel.html.in"),"__SQLITE_ASSETS__"=>files,
            "__RESULT_CLIENT__"=>readasset("client.js"),"__VENDOR_LICENSE__"=>vendor("LICENSE"))
end

function write_viewer(directory)
    mkpath(directory)
    page = render_viewer()
    mktemp(directory) do path,io
        write(io,page)
        close(io)
        Base.Filesystem.rename(path,joinpath(directory,"index.html"))
    end
end

function from_database(database,directory)
    ispath(directory) && error("Choose a new viewer directory")
    withdb(database;readonly=true) do db
        scalar(db,"PRAGMA application_id")==APP && scalar(db,"PRAGMA user_version")==SCHEMA_VERSION ||
            error("Choose a supported CitrusFSPM SQLite database")
    end
    write_viewer(directory)
    index = joinpath(directory,"index.html")
    receipt = (source="CitrusFSPM SQLite", schema_version=SCHEMA_VERSION, index_sha256=bytes2hex(open(sha256,index)))
    write(joinpath(directory,"viewer_receipt.json"),packed(receipt)*"\n")
    println(index)
end

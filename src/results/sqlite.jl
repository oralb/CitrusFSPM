# The pinned crop environment stays unchanged. Use SQLite's stable C API through
# Julia, without a second interpreter, driver process or SQL interpolation of data.
const LIB = get(ENV, "CITRUS_SQLITE_LIBRARY", Sys.iswindows() ? "winsqlite3" : "libsqlite3")
const Handle = Ptr{Cvoid}
const ROW = 100
const DONE = 101
const TRANSIENT = Handle(typemax(UInt))
struct Statement
    db::Handle
    handle::Handle
end

function checksqlite(db, rc)
    rc == 0 && return
    msg = db == C_NULL ? "cannot open database" :
        unsafe_string(ccall((:sqlite3_errmsg, LIB), Cstring, (Handle,), db))
    error("SQLite ($rc): $msg")
end

function withdb(f, path; readonly=false)
    holder = Ref{Handle}(C_NULL)
    flags = readonly ? 1 : 6   # READONLY or READWRITE | CREATE
    rc = ccall((:sqlite3_open_v2, LIB), Cint, (Cstring,Ref{Handle},Cint,Handle),
               path, holder, flags, C_NULL)
    db = holder[]
    try
        checksqlite(db, rc)
        f(db)
    finally
        db == C_NULL || ccall((:sqlite3_close_v2, LIB), Cint, (Handle,), db)
    end
end

function withstatement(f, db, sql)
    holder = Ref{Handle}(C_NULL)
    rc = ccall((:sqlite3_prepare_v2, LIB), Cint,
               (Handle,Cstring,Cint,Ref{Handle},Handle), db, sql, -1, holder, C_NULL)
    checksqlite(db, rc)
    stmt = Statement(db, holder[])
    try
        f(stmt)
    finally
        ccall((:sqlite3_finalize, LIB), Cint, (Handle,), stmt.handle)
    end
end

bind!(p,i,::Nothing) = ccall((:sqlite3_bind_null,LIB),Cint,(Handle,Cint),p,i)
bind!(p,i,x::Integer) = ccall((:sqlite3_bind_int64,LIB),Cint,(Handle,Cint,Int64),p,i,x)
bind!(p,i,x::AbstractFloat) = ccall((:sqlite3_bind_double,LIB),Cint,(Handle,Cint,Cdouble),p,i,x)
function bind!(p,i,x::AbstractString)
    s = String(x)
    ccall((:sqlite3_bind_text,LIB),Cint,(Handle,Cint,Ptr{UInt8},Cint,Handle),
          p,i,s,ncodeunits(s),TRANSIENT)
end
bind!(p,i,x::Dates.TimeType) = bind!(p,i,string(x))

function bindall!(stmt, params)
    p = stmt.handle
    checksqlite(stmt.db, ccall((:sqlite3_reset, LIB),Cint,(Handle,),p))
    n = ccall((:sqlite3_bind_parameter_count, LIB), Cint, (Handle,),p)
    length(params) == n || error("Expected $n SQLite parameters, received $(length(params))")
    for (i, value) in enumerate(params)
        checksqlite(stmt.db, bind!(p,i,value))
    end
end

# A single compiled INSERT is reused for every row of a streamed table.
function apply!(stmt, params=())
    bindall!(stmt,params)
    while true
        rc = ccall((:sqlite3_step, LIB), Cint, (Handle,), stmt.handle)
        rc == DONE && return
        rc == ROW || checksqlite(stmt.db, rc)
    end
end
execsql(db,sql,params=()) = withstatement(stmt -> apply!(stmt,params),db,sql)

function column(p,i)
    t = ccall((:sqlite3_column_type,LIB),Cint,(Handle,Cint),p,i)
    t == 5 && return nothing
    t == 1 && return ccall((:sqlite3_column_int64,LIB),Int64,(Handle,Cint),p,i)
    t == 2 && return ccall((:sqlite3_column_double,LIB),Cdouble,(Handle,Cint),p,i)
    t == 3 || error("Unexpected binary value in CitrusFSPM database")
    ptr = ccall((:sqlite3_column_text,LIB),Ptr{UInt8},(Handle,Cint),p,i)
    size = ccall((:sqlite3_column_bytes,LIB),Cint,(Handle,Cint),p,i)
    unsafe_string(ptr, size)
end
function query(db,sql,params=())
    withstatement(db,sql) do stmt
        bindall!(stmt,params)
        n = ccall((:sqlite3_column_count,LIB),Cint,(Handle,),stmt.handle)
        rows = Vector{Any}[]
        while true
            rc = ccall((:sqlite3_step,LIB),Cint,(Handle,),stmt.handle)
            rc == DONE && return rows
            rc == ROW || checksqlite(db,rc)
            push!(rows, Any[column(stmt.handle,i) for i in 0:n-1])
        end
    end
end
scalar(db,sql,params=()) = only(only(query(db,sql,params)))
ident(x) = "\"" * replace(x,"\"" => "\"\"") * "\""

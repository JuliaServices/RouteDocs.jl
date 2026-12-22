const METHODS = ("GET", "POST", "PUT", "PATCH", "DELETE")

"""
    strip_text(text) -> String

Trim `text` and join the lines of each paragraph, so documentation written as
wrapped source lines reads as flowing sentences. Blank lines, list items
(`- `, `1. `), and indented lines keep their line breaks.
"""
function strip_text(text::AbstractString)
    lines = split(strip(text), '\n')
    out = IOBuffer()
    for (i, line) in enumerate(lines)
        if i > 1
            prev = lines[i-1]
            keep = isempty(strip(line)) || isempty(strip(prev)) ||
                occursin(r"^\s*(-|\*|\d+\.)\s", line) || startswith(line, "    ")
            print(out, keep ? "\n" : " ")
        end
        print(out, rstrip(line))
    end
    return String(take!(out))
end

"A path, query, or tool parameter that is not a field of the JSON request body."
struct Param
    name::String
    type::Any
    required::Bool
    description::String
    enum::Vector{String}
    example::Any
end

"""
    param(name, type = String; description, required = false, enum = String[], example = nothing)

Document one query parameter (or override one path parameter). `type` is a Julia
type such as `String`, `Int`, `Bool`, `Date`, or `Vector{String}`; a vector query
parameter repeats its name once per value.
"""
param(name::AbstractString, type = String; description::AbstractString,
      required::Bool = false, enum = String[], example = nothing) =
    Param(String(name), type, required, String(description), String.(enum), example)

"""
    EffectSpec(name; openapi_key = nothing, warning = "", open_world = false, mutates = true)

Describe a domain side effect that endpoints can declare via `effects = [:name]`.

- `name`: effect identifier (for example `:notifies`, `:moves_money`, `:deploys_infra`).
- `openapi_key`: optional OpenAPI extension key emitted as `true` on operations with this
  effect (for example `"x-sends-notifications"`).
- `warning`: optional sentence appended to MCP tool descriptions reminding agents what to
  confirm before calling the tool.
- `open_world`: whether this effect interacts with external systems (`openWorldHint`).
- `mutates`: whether this effect changes external or persisted state (prevents `read_only = true`).
"""
struct EffectSpec
    name::Symbol
    openapi_key::Union{String,Nothing}
    warning::String
    open_world::Bool
    mutates::Bool
end

EffectSpec(name::Symbol; openapi_key::Union{AbstractString,Nothing} = nothing,
           warning::AbstractString = "", open_world::Bool = false, mutates::Bool = true) =
    EffectSpec(name, openapi_key === nothing ? nothing : String(openapi_key),
               strip_text(warning), open_world, mutates)

"""
    default_effects() -> Dict{Symbol,EffectSpec}

Default side-effect definitions (`:notifies` and `:moves_money`). Pass custom
effect dictionaries to [`Spec`](@ref) or register additional ones with
[`register_effect!`](@ref).
"""
function default_effects()
    return Dict{Symbol,EffectSpec}(
        :notifies => EffectSpec(:notifies;
            openapi_key = "x-sends-notifications",
            warning = "It sends email or text messages to people, so confirm the recipients and wording with the user first.",
            open_world = true,
            mutates = true),
        :moves_money => EffectSpec(:moves_money;
            openapi_key = "x-moves-money",
            warning = "It moves or records money, so confirm the exact amount with the user first.",
            open_world = true,
            mutates = true),
    )
end

"""
Agent-facing options for an endpoint that is exposed as an MCP tool.

- `name`: the tool name, `verb_object` in snake case (for example `create_order`).
- `title`: a short human title shown by MCP hosts.
- `guidance`: what an agent should know beyond the endpoint description: which
  tool to call first to get an ID, which sibling tool to use instead, and common
  mistakes. Plain sentences.
- `destructive`: the call removes data or cannot be undone (deletes, cancels,
  refunds). Hosts ask the person before running destructive tools.
- `idempotent`: repeating the same call has no further effect. Defaults to true
  for PUT and DELETE and false for POST.
- `read_only`: override whether the tool only reads data (`true` or `false`).
  Defaults to `true` for `GET` routes and tools named `preview_*` or
  `validate_*`, and `false` otherwise. Use `read_only = true` for `POST`
  query/report routes that accept a JSON filter body without mutating state.
  Tools marked destructive or carrying mutating effects are always described as
  changing data.
- `open_world`: override MCP `openWorldHint` (`true` or `false`). Defaults to
  `true` when any declared endpoint effect has `open_world = true`, else `false`.
- `widget`: optional display widget identifier for the result, or `nothing`.
- `meta`: arbitrary app-specific tool metadata (such as scopes, UI hints, or
  categories) carried through to [`McpTool`](@ref).
- `rename`: maps a body field name to a different argument name when it would
  collide with a path or query parameter.
- `omit`: body fields agents may not set; the server uses their defaults.
- `auto_key`: a body field holding an idempotency key (such as `operation_key`)
  that the MCP server fills in when the agent leaves it out, so the argument is
  optional.
- `defaults`: values the MCP server sends for query or body tool arguments the
  agent leaves out, such as `(limit = 50,)`. Use the exposed argument name after
  any rename. An auto-generated key cannot have a fixed default.
"""
struct Tool
    name::String
    title::String
    guidance::String
    destructive::Bool
    idempotent::Union{Bool,Nothing}
    read_only::Union{Bool,Nothing}
    open_world::Union{Bool,Nothing}
    widget::Union{Symbol,Nothing}
    meta::Dict{String,Any}
    rename::Dict{String,String}
    omit::Vector{String}
    auto_key::String
    defaults::Dict{String,Any}
end

function _kv_dict(x)
    out = Dict{String,Any}()
    if x isa AbstractDict || x isa NamedTuple
        for (k, v) in pairs(x)
            out[String(k)] = v
        end
    else
        for kv in x
            kv isa Pair || throw(ArgumentError("expected a Dict, NamedTuple, or collection of Pairs; got $(typeof(kv))"))
            out[String(first(kv))] = last(kv)
        end
    end
    return out
end

"See [`Tool`](@ref)."
tool(name::AbstractString; title::AbstractString, guidance::AbstractString = "",
     destructive::Bool = false, idempotent::Union{Bool,Nothing} = nothing,
     read_only::Union{Bool,Nothing} = nothing,
     open_world::Union{Bool,Nothing} = nothing,
     widget::Union{Symbol,Nothing} = nothing,
     meta = (;),
     rename = Dict{String,String}(),
     omit = String[], auto_key::AbstractString = "", defaults = (;)) =
    Tool(String(name), String(title), strip_text(guidance), destructive, idempotent, read_only,
         open_world, widget,
         _kv_dict(meta),
         Dict{String,String}(String(k) => String(v) for (k, v) in pairs(rename)),
         String.(collect(omit)), String(auto_key),
         Dict{String,Any}(String(k) => v for (k, v) in pairs(defaults)))

"An endpoint deliberately left out of the MCP tools, and why."
struct Exclusion
    reason::String
end

"""
    excluded(reason)

Leave an endpoint out of the MCP tools. The reason names what an agent should use
instead when there is an alternative, for example "CSV download; list_orders
returns the same rows as JSON".
"""
excluded(reason::AbstractString) = Exclusion(String(reason))

"A documented group of endpoints: one OpenAPI tag."
struct Group
    slug::String
    label::String
    description::String
end

struct Endpoint
    method::String
    path::String
    group::String
    summary::String
    description::String
    access::String
    audience::Symbol
    path_params::Vector{Param}
    query::Vector{Param}
    body::Any
    body_required::Bool
    required::Vector{String}
    fields::Dict{String,Dict{String,Any}}
    response::Any
    returns::String
    status::Int
    content_type::String
    errors::Vector{Pair{Int,String}}
    notifies::Bool
    moves_money::Bool
    effects::Vector{Symbol}
    extensions::Dict{String,Any}
    mcp::Union{Tool,Exclusion}
    operation_id::Union{String,Nothing}
    source::String
end

"""
    Spec(; path_params = Dict{String,String}(), effects = default_effects())

An isolated API specification container holding documented [`Group`](@ref)s,
[`Endpoint`](@ref)s, shared path parameter descriptions, and registered
[`EffectSpec`](@ref)s. Pass a `Spec` as the first argument to [`group`](@ref),
[`endpoint`](@ref), [`openapi`](@ref), [`mcp_tools`](@ref), and [`problems`](@ref)
to document multiple independent APIs in the same Julia session without sharing global
state.
"""
mutable struct Spec
    groups::Vector{Group}
    endpoints::Vector{Endpoint}
    current_group::Base.RefValue{String}
    path_params::Dict{String,String}
    effects::Dict{Symbol,EffectSpec}
end

function Spec(; path_params = Dict{String,String}(), effects::AbstractDict = default_effects())
    pp = Dict{String,String}(String(k) => String(v) for (k, v) in pairs(path_params))
    ef = Dict{Symbol,EffectSpec}(Symbol(k) => v for (k, v) in pairs(effects))
    return Spec(Group[], Endpoint[], Ref(""), pp, ef)
end

"The default global API specification used by methods that omit an explicit [`Spec`](@ref)."
const DEFAULT_SPEC = Spec()

"Every group documented on [`DEFAULT_SPEC`](@ref), in documentation order."
const GROUPS = DEFAULT_SPEC.groups
"Every endpoint documented on [`DEFAULT_SPEC`](@ref), in documentation order."
const ENDPOINTS = DEFAULT_SPEC.endpoints
const CURRENT_GROUP = DEFAULT_SPEC.current_group
"Registered side effects on [`DEFAULT_SPEC`](@ref)."
const EFFECTS = DEFAULT_SPEC.effects

"""
Descriptions of path parameters shared by many endpoints on [`DEFAULT_SPEC`](@ref), by
name, such as `"user_id" => "User ID."`. Fill it before documenting endpoints:
[`endpoint`](@ref) copies the description of each `{name}` in its path from here, unless
its `params` keyword gives one.
"""
const PATH_PARAMS = DEFAULT_SPEC.path_params

"""
    register_effect!([spec::Spec,] name::Symbol; openapi_key = nothing, warning = "", open_world = false, mutates = true)

Register a custom side effect on `spec` (default [`DEFAULT_SPEC`](@ref)) so endpoints can
declare `effects = [name]`.
"""
function register_effect!(spec::Spec, name::Symbol;
                          openapi_key::Union{AbstractString,Nothing} = nothing,
                          warning::AbstractString = "",
                          open_world::Bool = false,
                          mutates::Bool = true)
    spec.effects[name] = EffectSpec(name; openapi_key, warning, open_world, mutates)
    return spec.effects[name]
end

register_effect!(name::Symbol; kw...) = register_effect!(DEFAULT_SPEC, name; kw...)

"Forget every documented group and endpoint on `spec` (default [`DEFAULT_SPEC`](@ref))."
function reset!(spec::Spec = DEFAULT_SPEC)
    empty!(spec.groups)
    empty!(spec.endpoints)
    spec.current_group[] = ""
    return nothing
end

"""
    group([spec::Spec,] slug; label, description)

Start a section of the API. Endpoints documented after this call belong to it
until the next `group` call.
"""
function group(spec::Spec, slug::AbstractString; label::AbstractString, description::AbstractString)
    any(g -> g.slug == slug, spec.groups) && throw(ArgumentError("API group $(slug) is defined twice"))
    push!(spec.groups, Group(String(slug), String(label), strip_text(description)))
    spec.current_group[] = String(slug)
    return nothing
end

group(slug::AbstractString; label::AbstractString, description::AbstractString) =
    group(DEFAULT_SPEC, slug; label, description)

"""
    endpoint([spec::Spec,] "METHOD /v1/path/{param}"; summary, description, access, returns, mcp, ...)

Document one route in the current [`group`](@ref). The path uses `{name}` for
each path parameter. Shared names take their description from `spec.path_params`
([`PATH_PARAMS`](@ref) on [`DEFAULT_SPEC`](@ref)), and `params = (name = "description",)`
overrides or adds one.

Keywords:
- `summary`: one line, an imperative phrase ("Add one item to an order").
- `description`: what the endpoint does, its rules, and its side effects, in plain
  sentences for someone who has never seen the code.
- `access`: who may call it ("Account admins", "Any signed-in user", "Anyone").
- `returns`: what the response contains.
- `query`: a vector of [`param`](@ref)s.
- `body`: the request struct parsed by the handler. Its field docstrings are the
  field documentation. `body_required = false` when the body may be omitted.
- `required`: body fields the handler rejects when missing or blank, beyond the
  fields that have no default.
- `fields`: JSON Schema keywords added to a body field, for example
  `(status = (enum = ["open", "closed"],),)`.
- `response`: the Julia type serialized as the response, when there is one.
- `status`: the success status (200, 201, or 204).
- `content_type`: the success media type when it is not JSON.
- `errors`: `status => "when it happens"` pairs worth knowing about.
- `effects`: collection of declared side-effect symbols registered on `spec` (for example
  `[:notifies, :deploys_infra]`).
- `notifies`: shorthand for including `:notifies` in `effects`.
- `moves_money`: shorthand for including `:moves_money` in `effects`.
- `extensions`: custom OpenAPI extension entries (for example `Dict("x-rate-limit" => 60)`).
- `audience`: `:official` (default) for the public API. Pass custom audiences via the
  `audiences` keyword of [`openapi`](@ref), [`mcp_tools`](@ref), and [`problems`](@ref).
- `mcp`: a [`tool`](@ref) or an [`excluded`](@ref) reason.
- `operation_id`: explicit OpenAPI `operationId` override.
- `source`: where the documentation is, for [`problems`](@ref) messages.
"""
function endpoint(spec::Spec, route::AbstractString;
                  summary::AbstractString,
                  description::AbstractString = "",
                  access::AbstractString = "",
                  returns::AbstractString = "",
                  params = (;),
                  query = Param[],
                  body = nothing,
                  body_required::Bool = body !== nothing,
                  required = String[],
                  fields = (;),
                  response = nothing,
                  status::Integer = 200,
                  content_type::AbstractString = "application/json",
                  errors = Pair{Int,String}[],
                  notifies::Bool = false,
                  moves_money::Bool = false,
                  effects = Symbol[],
                  extensions = (;),
                  audience::Symbol = :official,
                  mcp::Union{Tool,Exclusion} = Exclusion(""),
                  operation_id::Union{AbstractString,Nothing} = nothing,
                  source::AbstractString = caller_source())
    isempty(spec.current_group[]) && throw(ArgumentError("call RouteDocs.group before documenting $(route)"))
    parts = split(strip(route), ' '; limit = 2)
    length(parts) == 2 || throw(ArgumentError("route must look like \"GET /v1/...\": $(route)"))
    method, path = String(parts[1]), String(parts[2])
    method in METHODS || throw(ArgumentError("unknown method in $(route)"))
    overrides = Dict{String,String}(String(k) => String(v) for (k, v) in pairs(params))
    path_params = Param[]
    for name in path_param_names(path)
        text = get(overrides, name, get(spec.path_params, name, ""))
        push!(path_params, Param(name, String, true, text, String[], nothing))
    end
    for name in keys(overrides)
        name in path_param_names(path) ||
            throw(ArgumentError("$(route) documents path parameter $(name), which is not in its path"))
    end
    effect_list = Symbol[]
    for eff in effects
        sym = Symbol(eff)
        sym in effect_list || push!(effect_list, sym)
    end
    if notifies && !(:notifies in effect_list)
        push!(effect_list, :notifies)
    end
    if moves_money && !(:moves_money in effect_list)
        push!(effect_list, :moves_money)
    end
    ext_dict = _kv_dict(extensions)
    ep = Endpoint(
        method, path, spec.current_group[], strip_text(summary), strip_text(description),
        strip_text(access), audience, path_params, collect(Param, query), body, body_required,
        String.(collect(required)),
        Dict{String,Dict{String,Any}}(String(k) => Dict{String,Any}(String(kk) => vv for (kk, vv) in pairs(v))
                                      for (k, v) in pairs(fields)),
        response, strip_text(returns), Int(status), String(content_type),
        Pair{Int,String}[Int(first(e)) => strip_text(last(e)) for e in errors],
        :notifies in effect_list, :moves_money in effect_list, effect_list, ext_dict,
        mcp, operation_id === nothing ? nothing : String(strip(operation_id)), String(source))
    push!(spec.endpoints, ep)
    return nothing
end

endpoint(route::AbstractString; kw...) = endpoint(DEFAULT_SPEC, route; kw...)

"""
    routes_from(router) -> Set{Tuple{String,String}}

Extract `(method, path)` pairs from a web framework router for use with
[`problems`](@ref). Load `Servo` to enable `routes_from(::Servo.Router)` via the
`RouteDocsServoExt` package extension.
"""
function routes_from end

"The `directory/file:line` of the first caller outside this package."
function caller_source()
    for frame in stacktrace()
        file = String(frame.file)
        dirname(file) == @__DIR__() && continue
        return string(joinpath(basename(dirname(file)), basename(file)), ":", frame.line)
    end
    return "unknown"
end

"The `{name}` segments of a documented path, in order."
path_param_names(path::AbstractString) = [String(m.captures[1]) for m in eachmatch(r"\{([A-Za-z_][A-Za-z0-9_]*)\}", path)]

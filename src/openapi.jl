const KEY_ORDER = ["openapi", "info", "servers", "id", "operationId", "method", "path",
    "group", "groupLabel", "summary", "description", "tags", "paths", "components",
    "type", "format", "title", "properties",
    "required", "items", "enum", "default", "examples", "example", "additionalProperties",
    "name", "in", "schema", "parameters", "requestBody", "responses", "security"]

"""
    ordered(x; property_order = nothing) -> value with deterministic key order

Recursively copy `x`, turning dictionaries into insertion-ordered JSON objects
whose keys follow `KEY_ORDER` and then sort alphabetically, so generated files
diff cleanly. `properties` of an object schema keep `property_order` when given.
"""
function ordered(@nospecialize(x); property_order::Union{Nothing,Vector{String}} = nothing)
    x isa JSON.Object && return x  # already ordered
    x isa AbstractDict && !(keytype(x) <: AbstractString) &&
        return ordered(Dict{String,Any}(string(k) => v for (k, v) in x); property_order)
    if x isa AbstractDict
        keys_sorted = sort!(String[String(k) for k in keys(x)]; by = k -> (something(findfirst(==(k), KEY_ORDER), length(KEY_ORDER) + 1), k))
        out = JSON.Object{String,Any}()
        for k in keys_sorted
            v = x[k]
            if k == "properties" && property_order !== nothing && v isa AbstractDict
                props = JSON.Object{String,Any}()
                for name in property_order
                    haskey(v, name) && (props[name] = ordered(v[name]))
                end
                for name in sort!(String[String(n) for n in keys(v)])
                    haskey(props, name) || (props[name] = ordered(v[name]))
                end
                out[k] = props
            else
                out[k] = ordered(v)
            end
        end
        return out
    elseif x isa AbstractVector || x isa Tuple
        return Any[ordered(v) for v in x]
    end
    return x
end

"The OpenAPI `operationId` of `e`: its explicit `operation_id`, its MCP tool name, or one made from its method and path."
function operation_id(e::Endpoint)
    e.operation_id !== nothing && return e.operation_id
    e.mcp isa Tool && return (e.mcp::Tool).name
    slug = replace(lowercase(e.path), r"[{}]" => "", r"[^a-z0-9]+" => "_")
    return string(lowercase(e.method), "_", strip(slug, '_'))
end

"""
    openapi(spec::Spec; title, version, ...) -> JSON.Object
    openapi(endpoints = ENDPOINTS; title, version, description = "", servers = [],
            security_schemes = Dict(), security = e -> nothing, error_schema = nothing,
            audiences = (:official,), groups = GROUPS, effects = EFFECTS) -> JSON.Object

The OpenAPI 3.1 document for every endpoint whose `audience` is in `audiences`, with keys
in a fixed order so the written file diffs cleanly.

- `title`, `version`, `description`: the document's `info`.
- `servers`: base URLs of the API.
- `security_schemes`: `components.securitySchemes`.
- `security`: a function of an [`Endpoint`](@ref) returning its operation's `security`
  list, `[]` for unauthenticated routes, or `nothing` to omit the key.
- `error_schema`: the JSON Schema of every error response body, added as
  `components.schemas.Error` and referenced by each endpoint's `errors`.
- `audiences`: endpoint audiences to include (default `(:official,)`).
- `groups`: group definitions for OpenAPI `tags` (default `GROUPS`, or `spec.groups`).
- `effects`: registered [`EffectSpec`](@ref)s for emitting OpenAPI `x-*` effect flags.

Each operation also carries `x-mcp-tool` (its tool name) or `x-mcp-excluded`
(the reason it has none), any `openapi_key` configured on its declared effects,
and any custom `extensions` on the endpoint.
"""
function openapi(endpoints::Vector{Endpoint} = ENDPOINTS; title::AbstractString,
                 version::AbstractString, description::AbstractString = "",
                 servers = String[], security_schemes = Dict{String,Any}(),
                 security = e -> nothing, error_schema = nothing,
                 audiences = (:official,), groups::Vector{Group} = GROUPS,
                 effects::AbstractDict = EFFECTS)
    refs = Dict{String,Any}()
    paths = Dict{String,Any}()
    used_groups = Set{String}()
    for e in endpoints
        e.audience in audiences || continue
        push!(used_groups, e.group)
        op = Dict{String,Any}(
            "operationId" => operation_id(e),
            "summary" => e.summary,
            "description" => join(filter(!isempty, [e.description, isempty(e.access) ? "" : "**Who can use this:** " * e.access]), "\n\n"),
            "tags" => [e.group],
        )
        params = Any[]
        for p in e.path_params
            push!(params, Dict{String,Any}("name" => p.name, "in" => "path", "required" => true,
                "description" => p.description, "schema" => Dict{String,Any}("type" => "string")))
        end
        for p in e.query
            s = param_schema(p)
            delete!(s, "description")
            push!(params, Dict{String,Any}("name" => p.name, "in" => "query", "required" => p.required,
                "description" => p.description, "schema" => s))
        end
        isempty(params) || (op["parameters"] = params)
        if e.body !== nothing
            body_schema = schema(e.body; refs)
            if !isempty(e.required) || !isempty(e.fields)
                # Endpoint-level rules refine the shared struct schema for this operation.
                inline = schema(e.body)
                req = Set{String}(get(inline, "required", String[]))
                union!(req, e.required)
                isempty(req) || (inline["required"] = sort!(collect(req)))
                for (name, extra) in e.fields
                    inline["properties"][name] = with_fields(inline["properties"][name], extra)
                end
                body_schema = inline
            end
            op["requestBody"] = Dict{String,Any}("required" => e.body_required,
                "content" => Dict{String,Any}("application/json" => Dict{String,Any}("schema" => body_schema)))
        end
        success = Dict{String,Any}("description" => isempty(e.returns) ? "Success." : e.returns)
        if e.status != 204
            s = e.response === nothing ? Dict{String,Any}() : schema(e.response; refs)
            success["content"] = Dict{String,Any}(e.content_type => Dict{String,Any}("schema" => s))
        end
        responses = Dict{String,Any}(string(e.status) => success)
        for (status, text) in e.errors
            r = Dict{String,Any}("description" => text)
            error_schema === nothing || (r["content"] = Dict{String,Any}("application/json" => Dict{String,Any}(
                "schema" => Dict{String,Any}("\$ref" => "#/components/schemas/Error"))))
            responses[string(status)] = r
        end
        op["responses"] = responses
        requirements = security(e)
        requirements === nothing || (op["security"] = requirements)
        if e.mcp isa Tool
            op["x-mcp-tool"] = (e.mcp::Tool).name
        else
            op["x-mcp-excluded"] = (e.mcp::Exclusion).reason
        end
        for spec in _effect_specs(e, effects)
            spec.openapi_key === nothing || (op[spec.openapi_key] = true)
        end
        for (k, v) in e.extensions
            op[k] = v
        end
        get!(paths, e.path, Dict{String,Any}())[lowercase(e.method)] = op
    end
    error_schema === nothing || (refs["Error"] = error_schema)
    tags = Any[Dict{String,Any}("name" => g.slug, "x-displayName" => g.label, "description" => g.description)
               for g in groups if g.slug in used_groups]
    info = Dict{String,Any}("title" => String(title), "version" => String(version))
    isempty(description) || (info["description"] = String(description))
    components = Dict{String,Any}("schemas" => refs)
    isempty(security_schemes) || (components["securitySchemes"] = security_schemes)
    doc = Dict{String,Any}("openapi" => "3.1.0", "info" => info, "tags" => tags,
                           "paths" => paths, "components" => components)
    isempty(servers) || (doc["servers"] = Any[Dict{String,Any}("url" => String(url)) for url in servers])
    return ordered(doc)
end

openapi(spec::Spec; groups::Vector{Group} = spec.groups, effects::AbstractDict = spec.effects, kw...) =
    openapi(spec.endpoints; groups, effects, kw...)

"""
    openapi_json(spec_or_endpoints = DEFAULT_SPEC; pretty = 2, kwargs...) -> String

Serialize the OpenAPI 3.1 document from [`openapi`](@ref) as formatted JSON ending with
a newline.
"""
function openapi_json(target::Union{Spec,Vector{Endpoint}} = DEFAULT_SPEC; pretty::Int = 2, kw...)
    doc = openapi(target; kw...)
    return pretty > 0 ? JSON.json(doc; pretty) * "\n" : JSON.json(doc)
end

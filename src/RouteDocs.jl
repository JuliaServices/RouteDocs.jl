"""
    RouteDocs

Document an HTTP API once, in Julia, and generate its OpenAPI 3.1 document and
its Model Context Protocol (MCP) tool definitions from that one description.

Routes are documented into a [`Spec`](@ref) (or the default module-level spec) with
[`group`](@ref) and [`endpoint`](@ref), usually in a file next to the code that serves
them. Request and response bodies are Julia structs: their JSON shape, types, and
defaults are read from the struct, and each field's description from its field
docstring. [`openapi`](@ref), [`openapi_json`](@ref), and [`mcp_tools`](@ref) build the
outputs, and [`problems`](@ref) lists every gap that would leave one of them incomplete.
"""
module RouteDocs

using Dates, JSON, StructUtils

include("spec.jl")
include("schema.jl")
include("mcp.jl")
include("openapi.jl")
include("checks.jl")

@static if VERSION >= v"1.11"
    eval(Meta.parse(
        "public Spec, DEFAULT_SPEC, Group, Endpoint, Param, Tool, Exclusion, EffectSpec, " *
        "ToolArgument, McpTool, GROUPS, ENDPOINTS, PATH_PARAMS, EFFECTS, CORE_TOOL_VERBS, TOOL_VERBS, " *
        "default_effects, register_effect!, reset!, group, endpoint, param, tool, excluded, " *
        "routes_from, schema, field_docs, type_doc, json_fields, shape_text, example_value, " *
        "ordered, operation_id, openapi, openapi_json, is_tool, tool_arguments, body_fields, " *
        "mcp_tools, tool_description, tool_definition, problems, contract_problems"))
end

end

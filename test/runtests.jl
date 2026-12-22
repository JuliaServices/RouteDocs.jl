using Dates, JSON, RouteDocs, Test

RouteDocs.PATH_PARAMS["note_id"] = "Note ID. Get it from `list_notes`."
include("example/api.jl")

const ROUTES = Set([("POST", "/v1/notes"), ("GET", "/v1/notes"), ("GET", "/v1/notes/{note_id}"),
    ("DELETE", "/v1/notes/{note_id}"), ("POST", "/v1/notes/{note_id}/share"), ("GET", "/internal/health")])
const WIDGETS = Set([:note])
const VERBS = (RouteDocs.TOOL_VERBS..., "share")

endpoint(method, path) = only(e for e in RouteDocs.ENDPOINTS if e.method == method && e.path == path)

module Other
using StructUtils
"Another module's note."
@kwarg struct Note
    "Its title."
    title::String
end
end

"An instant type other than `DateTime`, as `Dates.Timestamp` is."
struct Stamp <: Dates.AbstractDateTime
    ticks::Int64
end

"Document one more route without keeping it in `ENDPOINTS`."
function scratch_endpoint(route; kw...)
    RouteDocs.endpoint(route; summary = "Scratch route", description = "A scratch route.",
                       access = "Anyone.", returns = "Nothing much.", kw...)
    return pop!(RouteDocs.ENDPOINTS)
end

@testset "RouteDocs" begin

@testset "documenting routes" begin
    @test [g.slug for g in RouteDocs.GROUPS] == ["notes", "internal"]
    @test RouteDocs.GROUPS[1].description == "Short notes that people write and share. Each note has a color."
    @test length(RouteDocs.ENDPOINTS) == 6
    e = endpoint("GET", "/v1/notes/{note_id}")
    @test e.group == "notes"
    @test only(e.path_params).description == "Note ID. Get it from `list_notes`."
    @test occursin(r"^example[/\\]api\.jl:\d+$", e.source)
    @test_throws ArgumentError RouteDocs.endpoint("/v1/notes"; summary = "No method")
    @test_throws ArgumentError RouteDocs.endpoint("FETCH /v1/notes"; summary = "Unknown method")
    @test_throws ArgumentError RouteDocs.endpoint("GET /v1/notes"; summary = "Bad param", params = (user_id = "User ID.",))
    @test_throws ArgumentError RouteDocs.group("notes"; label = "Notes", description = "Again.")
    @test length(RouteDocs.ENDPOINTS) == 6
end

@testset "strip_text" begin
    @test RouteDocs.strip_text("\nOne line\ngoes on.\n\nNext paragraph.\n") == "One line goes on.\n\nNext paragraph."
    @test RouteDocs.strip_text("Steps:\n- first\n- second") == "Steps:\n- first\n- second"
end

@testset "problems" begin
    @test RouteDocs.problems(; routes = ROUTES, widgets = WIDGETS, verbs = VERBS) == String[]
    issues = RouteDocs.problems(; routes = push!(copy(ROUTES), ("GET", "/v1/tags")))
    @test "GET /v1/tags is registered but not documented" in issues
    @test any(i -> occursin("uses widget note, which the MCP server does not define", i), issues)
    @test any(i -> occursin("tool name share_note should start with a verb", i), issues)

    RouteDocs.endpoint("GET /v1/notes/{note_id}/history";
        summary = "Read a note's history.",
        description = "Like `get_notes`, with every earlier version.",
        mcp = RouteDocs.tool("get_note_history"; title = ""))
    bad = pop!(RouteDocs.ENDPOINTS)
    issues = RouteDocs.problems(; routes = ROUTES, widgets = WIDGETS, verbs = VERBS,
                                endpoints = [RouteDocs.ENDPOINTS; bad])
    where_ = "GET /v1/notes/{note_id}/history ($(bad.source))"
    @test "$(where_) is documented but no such route is registered" in issues
    @test "$(where_) summary should not end with a period" in issues
    @test "$(where_) needs `access` (who can use it)" in issues
    @test "$(where_) needs `returns`" in issues
    @test "$(where_) tool needs a title" in issues
    @test "$(where_) mentions `get_notes`, which is not an MCP tool" in issues
end

@testset "OpenAPI" begin
    security(e) = e.path == "/v1/notes" && e.method == "GET" ? Any[] : Any[Dict("token" => String[])]
    error_schema = Dict{String,Any}("type" => "object", "properties" => Dict{String,Any}(
        "message" => Dict{String,Any}("type" => "string")))
    doc = RouteDocs.openapi(; title = "Notes API", version = "1.2.0", description = "Notes.",
        servers = ["https://api.example.com"],
        security_schemes = Dict{String,Any}("token" => Dict{String,Any}("type" => "http", "scheme" => "bearer")),
        security, error_schema)
    @test collect(keys(doc))[1:3] == ["openapi", "info", "servers"]
    @test doc["openapi"] == "3.1.0"
    @test doc["info"]["title"] == "Notes API" && doc["info"]["version"] == "1.2.0"
    @test doc["servers"] == [Dict("url" => "https://api.example.com")]
    @test sort(collect(keys(doc["paths"]))) == ["/v1/notes", "/v1/notes/{note_id}", "/v1/notes/{note_id}/share"]
    @test [t["name"] for t in doc["tags"]] == ["notes"]

    create = doc["paths"]["/v1/notes"]["post"]
    @test create["operationId"] == "create_note"
    @test create["x-mcp-tool"] == "create_note"
    @test create["security"] == [Dict("token" => String[])]
    body = create["requestBody"]["content"]["application/json"]["schema"]
    @test body["required"] == ["text"]
    @test body["properties"]["color"]["enum"] == ["yellow", "blue"]
    @test body["properties"]["text"]["description"] == "What the note says."
    @test create["responses"]["201"]["content"]["application/json"]["schema"] ==
        Dict("\$ref" => "#/components/schemas/NoteResponse")
    @test create["responses"]["400"]["content"]["application/json"]["schema"] ==
        Dict("\$ref" => "#/components/schemas/Error")
    @test doc["paths"]["/v1/notes"]["get"]["security"] == []
    @test !haskey(doc["paths"]["/v1/notes/{note_id}"]["delete"]["responses"]["204"], "content")
    @test doc["paths"]["/v1/notes/{note_id}/share"]["post"]["x-sends-notifications"] == true

    schemas = doc["components"]["schemas"]
    @test schemas["Error"] == error_schema
    @test schemas["Note"]["description"] == "A note."
    @test schemas["Note"]["required"] == ["id", "text", "created_at"]
    @test schemas["Note"]["properties"]["created_at"]["format"] == "date-time"
    @test RouteDocs.schema(Stamp) == Dict("type" => "string", "format" => "date-time")
    @test schemas["Note"]["properties"]["color"]["type"] == ["string", "null"]
    @test doc["components"]["securitySchemes"]["token"]["scheme"] == "bearer"
    @test JSON.parse(JSON.json(doc)) == JSON.parse(JSON.json(doc; pretty = 2))

    plain = RouteDocs.openapi(; title = "Notes API", version = "1")
    @test !haskey(plain, "servers")
    @test !haskey(plain["components"]["schemas"], "Error")
    @test !haskey(plain["paths"]["/v1/notes"]["post"], "security")
    @test !haskey(plain["paths"]["/v1/notes"]["post"]["responses"]["400"], "content")
end

@testset "MCP tools" begin
    tools = RouteDocs.mcp_tools(; service = "Notes", auto_key_note = "Leave it out and the server picks one.")
    @test [t.name for t in tools] == ["create_note", "list_notes", "get_note", "delete_note", "share_note"]
    byname = Dict(t.name => t for t in tools)

    create = byname["create_note"]
    @test [(a.name, a.location, a.required) for a in create.arguments] ==
        [("text", :body, true), ("color", :body, false), ("request_key", :body, false)]
    @test create.input_schema["required"] == ["text"]
    @test create.input_schema["additionalProperties"] == false
    @test create.input_schema["properties"]["text"]["minLength"] == 1
    @test create.input_schema["properties"]["request_key"]["description"] ==
        "A key that makes a repeated request create the note once. Leave it out and the server picks one."
    @test create.annotations == Dict("title" => "Write a note", "readOnlyHint" => false,
        "openWorldHint" => false, "destructiveHint" => false, "idempotentHint" => false)
    @test create.auto_key == "request_key" && create.widget == "note"
    @test occursin("\n\nThis changes Notes data.", create.description)
    @test startswith(create.description, "Write a note.\n\nSaves a new note.")
    @test occursin("Who can use this: Any signed-in user.", create.description)

    list = byname["list_notes"]
    @test list.input_schema["properties"]["limit"]["default"] == 20
    @test list.input_schema["properties"]["tag"]["type"] == "array"
    @test list.annotations["readOnlyHint"] == true
    @test occursin("Read-only: this changes nothing.", list.description)

    @test byname["get_note"].arguments[1].schema["description"] == "Note ID. Get it from `list_notes`."
    delete = byname["delete_note"]
    @test delete.annotations["destructiveHint"] == true && delete.annotations["idempotentHint"] == true
    @test occursin("get the user's explicit go-ahead first", delete.description)

    share = byname["share_note"]
    @test [(a.name, a.location, a.target) for a in share.arguments] ==
        [("note_id", :path, "note_id"), ("email", :body, "email"), ("into_note_id", :body, "note_id")]
    @test share.annotations["openWorldHint"] == true
    @test endswith(share.description, "Confirm the address with the user first.")

    definition = RouteDocs.tool_definition(share)
    @test sort(collect(keys(definition))) == ["annotations", "description", "inputSchema", "name", "title"]
    @test collect(keys(definition["inputSchema"]["properties"])) == ["note_id", "email", "into_note_id"]
    @test occursin("This changes data.", only(t for t in RouteDocs.mcp_tools() if t.name == "share_note").description)
end

@testset "shapes and examples" begin
    @test RouteDocs.shape_text(Example.CreateNoteRequest) ==
        "{ text?: string; color?: string | null; request_key?: string }"
    @test RouteDocs.shape_text(Example.NoteListResponse) == "{ notes?: Note[] }"
    @test RouteDocs.example_value(RouteDocs.schema(Example.Note)) ==
        Dict("id" => "string", "text" => "string", "created_at" => "2026-11-07T18:30:00Z")
end

@testset "contract_problems" begin
    ok = RouteDocs.contract_problems(;
        bodies = [("POST", "/v1/notes", Example.CreateNoteRequest)],
        responses = [("GET", "/v1/notes/{note_id}", Example.NoteResponse)],
        query_params = [("GET", "/v1/notes", "limit")])
    @test ok == String[]
    issues = RouteDocs.contract_problems(;
        bodies = [("POST", "/v1/notes", Example.ShareNoteRequest), ("GET", "/v1/notes", Example.Note)],
        responses = [("GET", "/v1/notes/{note_id}", Example.NoteListResponse)],
        query_params = [("GET", "/v1/notes", "page")])
    @test length(issues) == 4
    @test any(i -> occursin("parses Main.Example.ShareNoteRequest but documents body", i), issues)
    @test any(i -> occursin("parses a Main.Example.Note body but documents none", i), issues)
    @test any(i -> occursin("returns Main.Example.NoteListResponse but documents response", i), issues)
    @test any(i -> occursin("reads query parameter `page`, which is not documented", i), issues)
end

@testset "edge cases" begin
    @test RouteDocs.path_param_names("/v1/users/{userId}/items/{item_id2}") == ["userId", "item_id2"]
    @test RouteDocs.ordered(Dict(:count => 1, :name => "a")) == Dict("count" => 1, "name" => "a")
    @test RouteDocs.schema(Base.UUID) == Dict("type" => "string", "format" => "uuid")
    @test Base.UUID(RouteDocs.example_value(RouteDocs.schema(Base.UUID))) isa Base.UUID
    # every example parses back into its type, including a Time, whose schema has a pattern
    for T in (Time, Date, DateTime, Base.UUID, Union{Nothing,Time})
        @test JSON.parse(JSON.json(RouteDocs.example_value(RouteDocs.schema(T))), T) isa T
    end
    @test Set(s["type"] for s in RouteDocs.schema(Union{Int,Missing})["anyOf"]) == Set(["integer", "null"])
    pair = RouteDocs.schema(Tuple{Int,String})
    @test pair["minItems"] == 2 && pair["maxItems"] == 2
    @test RouteDocs.example_value(pair) == [0, "string"]

    tags = scratch_endpoint("PUT /v1/notes/{note_id}/tags"; body = Set{String},
        mcp = RouteDocs.tool("set_note_tags"; title = "Set a note's tags"))
    (name, s, required) = only(RouteDocs.body_fields(tags))
    @test name == "body" && s["uniqueItems"] && required
    @test RouteDocs.problems(; routes = push!(copy(ROUTES), (tags.method, tags.path)), widgets = WIDGETS,
                             verbs = VERBS, endpoints = [RouteDocs.ENDPOINTS; tags]) ==
        ["PUT /v1/notes/{note_id}/tags ($(tags.source)) tool argument body has no description"]

    long = scratch_endpoint("POST /v1/notes/long"; body = Example.CreateNoteRequest, required = ["text"],
        fields = (text = (minLength = 3,),),
        query = [RouteDocs.param("page_size", Int; description = "Notes per page.", required = true)],
        mcp = RouteDocs.tool("create_long_note"; title = "Write a long note", defaults = (page_size = 10,)))
    tool = only(RouteDocs.mcp_tools([long]))
    @test tool.input_schema["properties"]["text"]["minLength"] == 3
    @test tool.input_schema["required"] == ["text"]

    clash = scratch_endpoint("GET /v1/other-notes"; response = Other.Note, mcp = RouteDocs.excluded("Only for the web app."))
    twin = scratch_endpoint("GET /v1/other_notes"; mcp = RouteDocs.excluded("Only for the web app."))
    issues = RouteDocs.problems(; routes = Set([("GET", "/v1/other-notes"), ("GET", "/v1/other_notes"), ROUTES...]),
                                widgets = WIDGETS, verbs = VERBS, endpoints = [RouteDocs.ENDPOINTS; clash; twin])
    @test any(i -> startswith(i, "OpenAPI schema name Note would stand for more than one type"), issues)
    @test "GET /v1/other_notes has the same OpenAPI operationId, get_v1_other_notes, as GET /v1/other-notes" in issues

    @test RouteDocs.schema(Union{Nothing,Missing}) == Dict("type" => "null")
    count_only = scratch_endpoint("GET /v1/notes/count"; response = Integer, mcp = RouteDocs.excluded("Only for the web app."))
    @test length(RouteDocs.contract_problems(; bodies = [], query_params = [],
        responses = [("GET", "/v1/notes/count", Bool)], endpoints = [count_only])) == 1
    @test isempty(RouteDocs.contract_problems(; bodies = [], query_params = [],
        responses = [("GET", "/v1/notes/count", Int)], endpoints = [count_only]))
    pair_only = scratch_endpoint("GET /v1/notes/pair"; response = Tuple{Integer}, mcp = RouteDocs.excluded("Only for the web app."))
    @test length(RouteDocs.contract_problems(; bodies = [], query_params = [],
        responses = [("GET", "/v1/notes/pair", Tuple{Bool})], endpoints = [pair_only])) == 1
    loose = scratch_endpoint("GET /v1/notes/loose"; response = Vector, mcp = RouteDocs.excluded("Only for the web app."))
    @test isempty(RouteDocs.contract_problems(; bodies = [], query_params = [],
        responses = [("GET", "/v1/notes/loose", Vector{Int})], endpoints = [loose]))
    anything = scratch_endpoint("POST /v1/notes/anything"; body = Any, response = Real, mcp = RouteDocs.excluded("Only for the web app."))
    @test isempty(RouteDocs.contract_problems(; query_params = [], endpoints = [anything],
        bodies = [("POST", "/v1/notes/anything", Int)], responses = [("POST", "/v1/notes/anything", Float64)]))
    named = scratch_endpoint("POST /v1/notes/named"; body = Dict{String,String}, required = ["name"],
        mcp = RouteDocs.excluded("Only for the web app."))
    doc = RouteDocs.openapi([named]; title = "Notes API", version = "1")
    @test doc["paths"]["/v1/notes/named"]["post"]["requestBody"]["content"]["application/json"]["schema"]["required"] == ["name"]

    optional = scratch_endpoint("PUT /v1/notes/{note_id}/text"; body = Union{Nothing,Example.CreateNoteRequest},
        fields = (text = (minLength = 3,),), mcp = RouteDocs.excluded("Only for the web app."))
    doc = RouteDocs.openapi([optional]; title = "Notes API", version = "1")
    @test doc["paths"]["/v1/notes/{note_id}/text"]["put"]["requestBody"]["content"]["application/json"]["schema"]["properties"]["text"]["minLength"] == 3
    quiet = scratch_endpoint("DELETE /v1/other/{note_id}"; response = Other.Note, status = 204, mcp = RouteDocs.excluded("Only for the web app."))
    @test !any(i -> occursin("schema name Note", i), RouteDocs.problems(; routes = Set([("DELETE", "/v1/other/{note_id}"), ROUTES...]),
        widgets = WIDGETS, verbs = VERBS, endpoints = [RouteDocs.ENDPOINTS; quiet]))

    maybe = scratch_endpoint("GET /v1/notes/maybe"; response = Union{Example.Note,Nothing}, mcp = RouteDocs.excluded("Only for the web app."))
    @test isempty(RouteDocs.contract_problems(; bodies = [], query_params = [],
        responses = [("GET", "/v1/notes/maybe", Nothing), ("GET", "/v1/notes/maybe", Example.Note)], endpoints = [maybe]))

    # POST read-only tool with body defaults and explicit OpenAPI operation_id override.
    report = scratch_endpoint("POST /v1/notes/search";
        body = Example.CreateNoteRequest,
        operation_id = "post_v1_notes_search",
        mcp = RouteDocs.tool("search_notes";
            title = "Search notes",
            read_only = true,
            defaults = (text = "all", color = "yellow")))
    @test RouteDocs.operation_id(report) == "post_v1_notes_search"
    report_doc = RouteDocs.openapi([report]; title = "Notes API", version = "1")
    @test report_doc["paths"]["/v1/notes/search"]["post"]["operationId"] == "post_v1_notes_search"
    @test report_doc["paths"]["/v1/notes/search"]["post"]["x-mcp-tool"] == "search_notes"
    report_tool = only(RouteDocs.mcp_tools([report]; service = "Notes"))
    @test report_tool.annotations["readOnlyHint"] == true
    @test !haskey(report_tool.annotations, "destructiveHint")
    @test !haskey(report_tool.annotations, "idempotentHint")
    @test occursin("Read-only: this changes nothing.", report_tool.description)
    @test !occursin("This changes Notes data.", report_tool.description)
    @test report_tool.input_schema["properties"]["text"]["default"] == "all"
    @test report_tool.input_schema["properties"]["color"]["default"] == "yellow"
    @test !haskey(report_tool.input_schema, "required")
    @test isempty(RouteDocs.problems(; routes = Set([("POST", "/v1/notes/search"), ROUTES...]),
        widgets = WIDGETS, verbs = VERBS, endpoints = [RouteDocs.ENDPOINTS; report]))

    # Explicit read_only = false overrides GET / preview_ / validate_ defaults.
    mutating_get = scratch_endpoint("GET /v1/notes/preview";
        mcp = RouteDocs.tool("preview_notes_with_side_effect"; title = "Preview", read_only = false))
    mutating_tool = only(RouteDocs.mcp_tools([mutating_get]; service = "Notes"))
    @test mutating_tool.annotations["readOnlyHint"] == false
    @test mutating_tool.annotations["destructiveHint"] == false
    @test occursin("This changes Notes data.", mutating_tool.description)

    # Problems catch read_only = true paired with side effects, empty operation_id, and invalid defaults.
    bad_readonly = scratch_endpoint("POST /v1/notes/{note_id}/bad-read";
        body = Example.CreateNoteRequest, notifies = true, operation_id = "  ",
        mcp = RouteDocs.tool("get_bad_read"; title = "Bad", read_only = true,
            defaults = (note_id = "1", missing_arg = 2)))
    bad_issues = RouteDocs.problems(; routes = Set([("POST", "/v1/notes/{note_id}/bad-read"), ROUTES...]),
        widgets = WIDGETS, verbs = VERBS, endpoints = [RouteDocs.ENDPOINTS; bad_readonly])
    @test any(i -> occursin("marked read_only = true but has side effects", i), bad_issues)
    @test any(i -> occursin("operation_id cannot be empty", i), bad_issues)
    @test any(i -> occursin("has a default for note_id", i), bad_issues)
    @test any(i -> occursin("has a default for missing_arg", i), bad_issues)
    @test !only(RouteDocs.mcp_tools([bad_readonly])).annotations["readOnlyHint"]

    # Known effects also override the inference from the method or tool name.
    for e in (scratch_endpoint("GET /v1/paid"; moves_money = true,
                  mcp = RouteDocs.tool("get_receipt"; title = "Receipt")),
              scratch_endpoint("POST /v1/delete"; mcp = RouteDocs.tool("preview_delete";
                  title = "Delete", destructive = true)))
        shown = only(RouteDocs.mcp_tools([e]))
        @test !shown.annotations["readOnlyHint"]
        @test !occursin("Read-only", shown.description)
    end

    renamed = scratch_endpoint("POST /v1/filtered"; body = Example.CreateNoteRequest,
        required = ["text"], operation_id = "  stableName  ",
        mcp = RouteDocs.tool("create_filtered"; title = "Filter", auto_key = "request_key",
            rename = (text = "filter", request_key = "key"), omit = ["color"],
            defaults = (filter = "any", text = "raw", key = "fixed", color = "red")))
    @test RouteDocs.operation_id(renamed) == "stableName"
    args = Dict(a.name => a for a in RouteDocs.tool_arguments(renamed))
    @test !args["filter"].required && args["filter"].schema["default"] == "any"
    @test !haskey(args["key"].schema, "default")
    issues = RouteDocs.problems(; routes = Set([("POST", "/v1/filtered"), ROUTES...]),
        widgets = WIDGETS, verbs = VERBS, endpoints = [RouteDocs.ENDPOINTS; renamed])
    @test any(i -> occursin("auto_key request_key cannot have a fixed default", i), issues)
    @test any(i -> occursin("has a default for text", i), issues)
    @test any(i -> occursin("has a default for color", i), issues)
end

@testset "isolated Spec, custom effects, extensions, audiences, and openapi_json" begin
    spec = RouteDocs.Spec(; path_params = Dict("item_id" => "Item ID. Get it from `list_items`."))
    RouteDocs.register_effect!(spec, :deploys_infra;
        openapi_key = "x-deploys-infra",
        warning = "It modifies live infrastructure, so confirm the target environment first.",
        open_world = true,
        mutates = true)
    RouteDocs.register_effect!(spec, :audit_logged;
        openapi_key = "x-audit-logged",
        open_world = false,
        mutates = false)

    RouteDocs.group(spec, "items"; label = "Items", description = "Inventory items.")
    RouteDocs.endpoint(spec, "GET /v1/items";
        summary = "List items",
        description = "Returns all items.",
        access = "Any signed-in user.",
        returns = "A list of items.",
        effects = [:audit_logged],
        extensions = ("x-rate-limit" => 120,),
        mcp = RouteDocs.tool("list_items";
            title = "List items",
            meta = (scope = "items:read", ui = "table")))
    RouteDocs.endpoint(spec, "POST /v1/items/{item_id}/deploy";
        summary = "Deploy an item",
        description = "Deploys the item to the target region.",
        access = "Deployment operators.",
        returns = "Deployment result.",
        effects = [:deploys_infra],
        mcp = RouteDocs.tool("deploy_item";
            title = "Deploy an item",
            meta = (scope = "items:deploy",)))
    RouteDocs.endpoint(spec, "GET /v1/items/{item_id}/beta";
        summary = "Read beta item metrics",
        description = "Returns experimental item metrics.",
        access = "Beta testers.",
        returns = "Metrics payload.",
        audience = :beta,
        mcp = RouteDocs.tool("get_item_beta";
            title = "Read beta item metrics",
            open_world = true))
    RouteDocs.endpoint(spec, "GET /v1/items/internal-status";
        summary = "Internal health check",
        audience = :internal)

    # Global DEFAULT_SPEC is untouched by Spec operations.
    @test length(RouteDocs.ENDPOINTS) == 6
    @test length(spec.endpoints) == 4
    @test !haskey(RouteDocs.EFFECTS, :deploys_infra)

    spec_routes = Set([
        ("GET", "/v1/items"),
        ("POST", "/v1/items/{item_id}/deploy"),
        ("GET", "/v1/items/{item_id}/beta"),
        ("GET", "/v1/items/internal-status"),
    ])

    # extra_verbs + allowed_audiences + custom audiences
    @test isempty(RouteDocs.problems(spec;
        routes = spec_routes,
        verbs = RouteDocs.CORE_TOOL_VERBS,
        extra_verbs = ("deploy",),
        audiences = (:official, :beta),
        allowed_audiences = (:official, :beta, :internal)))

    bad_aud = RouteDocs.problems(spec;
        routes = spec_routes,
        extra_verbs = ("deploy",),
        allowed_audiences = (:official, :internal))
    @test any(i -> occursin("has audience beta, which is not one of", i), bad_aud)

    # Custom OpenAPI extensions & effects
    doc = RouteDocs.openapi(spec; title = "Items API", version = "2.0.0")
    @test sort(collect(keys(doc["paths"]))) == ["/v1/items", "/v1/items/{item_id}/deploy"]
    @test doc["paths"]["/v1/items"]["get"]["x-audit-logged"] == true
    @test doc["paths"]["/v1/items"]["get"]["x-rate-limit"] == 120
    @test doc["paths"]["/v1/items/{item_id}/deploy"]["post"]["x-deploys-infra"] == true

    # Including :beta audience exposes the beta route too
    beta_doc = RouteDocs.openapi(spec; title = "Items API", version = "2.0.0", audiences = (:official, :beta))
    @test haskey(beta_doc["paths"], "/v1/items/{item_id}/beta")

    # openapi_json convenience helper
    json_str = RouteDocs.openapi_json(spec; title = "Items API", version = "2.0.0")
    @test endswith(json_str, "\n")
    @test JSON.parse(json_str)["info"]["title"] == "Items API"
    compact_str = RouteDocs.openapi_json(spec; title = "Items API", version = "2.0.0", pretty = 0)
    @test !occursin("\n", compact_str)

    # MCP tools: non-mutating effect preserves readOnlyHint, mutating effect sets openWorldHint & warning,
    # explicit open_world override works, and meta / include_meta work.
    tools = RouteDocs.mcp_tools(spec; service = "Items", audiences = (:official, :beta))
    @test [t.name for t in tools] == ["list_items", "deploy_item", "get_item_beta"]
    byname = Dict(t.name => t for t in tools)
    @test byname["list_items"].annotations["readOnlyHint"] == true
    @test byname["list_items"].annotations["openWorldHint"] == false
    @test byname["list_items"].meta == Dict("scope" => "items:read", "ui" => "table")
    @test !haskey(RouteDocs.tool_definition(byname["list_items"]), "_meta")
    @test RouteDocs.tool_definition(byname["list_items"]; include_meta = true)["_meta"]["scope"] == "items:read"

    @test byname["deploy_item"].annotations["readOnlyHint"] == false
    @test byname["deploy_item"].annotations["openWorldHint"] == true
    @test occursin("modifies live infrastructure", byname["deploy_item"].description)

    @test byname["get_item_beta"].annotations["readOnlyHint"] == true
    @test byname["get_item_beta"].annotations["openWorldHint"] == true

    # Unknown effect is flagged by problems and conservatively treated as mutating
    RouteDocs.endpoint(spec, "GET /v1/items/unknown-effect";
        summary = "Unknown effect route",
        description = "Uses an unregistered effect.",
        access = "Admins.",
        returns = "Nothing.",
        effects = [:not_registered],
        mcp = RouteDocs.tool("get_unknown_effect"; title = "Unknown", read_only = true))
    unk_issues = RouteDocs.problems(spec;
        routes = push!(copy(spec_routes), ("GET", "/v1/items/unknown-effect")),
        extra_verbs = ("deploy",))
    pop!(spec.endpoints)
    @test any(i -> occursin("declares unknown effect :not_registered", i), unk_issues)
    @test any(i -> occursin("marked read_only = true but has side effects", i), unk_issues)

    # contract_problems(spec; ...)
    @test isempty(RouteDocs.contract_problems(spec; bodies = [], responses = [], query_params = []))
    @test length(RouteDocs.contract_problems(spec; bodies = [], responses = [],
        query_params = [("GET", "/v1/items", "undocumented")])) == 1

    # reset!(spec) clears only spec, leaving DEFAULT_SPEC intact
    RouteDocs.reset!(spec)
    @test isempty(spec.endpoints) && isempty(spec.groups)
    @test length(RouteDocs.ENDPOINTS) == 6
end

@testset "reset!" begin
    RouteDocs.reset!()
    @test isempty(RouteDocs.ENDPOINTS) && isempty(RouteDocs.GROUPS)
    @test_throws ArgumentError RouteDocs.endpoint("GET /v1/notes"; summary = "No group yet")
end

@testset "RouteDocsServoExt" begin
    @eval using Servo
    router = Servo.Router()
    Servo.register!(router, :GET, "/v1/items", req -> "ok"; auth = Servo.Public(ratelimit = false))
    Servo.register!(router, :POST, "/v1/items/{item_id}", req -> "ok"; auth = Servo.Public(ratelimit = false))
    @test RouteDocs.routes_from(router) == Set([("GET", "/v1/items"), ("POST", "/v1/items/{item_id}")])
end

end

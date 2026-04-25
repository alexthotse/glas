import gleam/json
import gleam/dict
import gleam/list
import gleam/string
import gleam/option
import gleam/result
import gleam/io
import gleam/otp/actor

// ── Types ────────────────────────────────────────────────────────────────────

/// A JSON-RPC 2.0 request.
pub type JsonRpcRequest {
  JsonRpcRequest(
    jsonrpc: String,
    method: String,
    params: json.Json,
    id: option.Option(Int),
  )
}

/// A JSON-RPC 2.0 response.
pub type JsonRpcResponse {
  JsonRpcResponse(
    jsonrpc: String,
    result: option.Option(json.Json),
    error: option.Option(JsonRpcError),
    id: option.Option(Int),
  )
}

/// A JSON-RPC 2.0 error object.
pub type JsonRpcError {
  JsonRpcError(code: Int, message: String, data: option.Option(json.Json))
}

/// A JSON-RPC 2.0 notification (request without an ID).
pub type JsonRpcNotification {
  JsonRpcNotification(
    jsonrpc: String,
    method: String,
    params: json.Json,
  )
}

/// Standard JSON-RPC error codes.
pub const parse_error: Int = -32700
pub const invalid_request: Int = -32600
pub const method_not_found: Int = -32601
pub const invalid_params: Int = -32602
pub const internal_error: Int = -32603

// ── Parsing ─────────────────────────────────────────────────────────────────

/// Parse a JSON string into a JsonRpcRequest.
/// Handles both requests (with id) and notifications (without id).
pub fn parse_request(line: String) -> Result(JsonRpcRequest, String) {
  let trimmed = string.trim(line)
  case json.decode(trimmed) {
    Error(_) -> Error("Invalid JSON in request: " <> trimmed)
    Ok(json_val) -> parse_json_request(json_val)
  }
}

/// Parse a JSON value into a JsonRpcRequest.
fn parse_json_request(json_val: json.Json) -> Result(JsonRpcRequest, String) {
  // Validate jsonrpc version
  let jsonrpc =
    json.field(json_val, "jsonrpc")
    |> json.decode_string
    |> result.map_error(fn(_) { "Missing or invalid 'jsonrpc' field" })
  let jsonrpc = case jsonrpc {
    Ok("2.0") -> Ok("2.0")
    Ok(other) -> Error("Unsupported JSON-RPC version: " <> other)
    Err(e) -> Error(e)
  }

  // Validate method
  let method =
    json.field(json_val, "method")
    |> json.decode_string
    |> result.map_error(fn(_) { "Missing or invalid 'method' field" })

  // Extract params (optional)
  let params =
    case json.field(json_val, "params") {
      json.Null -> json.object([])
      other -> other
    }

  // Extract id (optional)
  let id =
    case json.field(json_val, "id") {
      json.Null -> option.None
      json.Int(i) -> option.Some(i)
      _ -> option.None
    }

  case jsonrpc, method {
    Ok(version), Ok(m) ->
      Ok(JsonRpcRequest(
        jsonrpc: version,
        method: m,
        params: params,
        id: id,
      ))
    Error(e), _ -> Error(e)
    _, Error(e) -> Error(e)
  }
}

// ── Encoding ────────────────────────────────────────────────────────────────

/// Encode a JsonRpcResponse as a JSON string with newline terminator.
pub fn encode_response(response: JsonRpcResponse) -> String {
  let json_val = response_to_json(response)
  json.to_string(json_val) <> "\n"
}

/// Encode a JSON-RPC notification as a JSON string with newline terminator.
pub fn encode_notification(method: String, params: json.Json) -> String {
  let json_val = json.object([
    #("jsonrpc", json.string("2.0")),
    #("method", json.string(method)),
    #("params", params),
  ])
  json.to_string(json_val) <> "\n"
}

/// Encode a stream event notification for the agent.
pub fn encode_stream_notification(event: json.Json) -> String {
  encode_notification("agent/stream", event)
}

/// Convert a JsonRpcResponse to a JSON value.
fn response_to_json(response: JsonRpcResponse) -> json.Json {
  let base = [#("jsonrpc", json.string("2.0"))]

  let with_result =
    case response.result {
      option.Some(result) -> list.append(base, [#("result", result)])
      option.None -> base
    }

  let with_error =
    case response.error {
      option.Some(error) ->
        let error_json = json.object([
          #("code", json.int(error.code)),
          #("message", json.string(error.message)),
          ..case error.data {
            option.Some(d) -> [#("data", d)]
            option.None -> []
          },
        ])
        list.append(with_result, [#("error", error_json)])
      option.None -> with_result
    }

  let with_id =
    case response.id {
      option.Some(id_val) ->
        list.append(with_error, [#("id", json.int(id_val))])
      option.None -> with_error
    }

  json.object(with_id)
}

// ── Response Builders ───────────────────────────────────────────────────────

/// Create a success response with a result.
pub fn make_result(result: json.Json, id: Int) -> JsonRpcResponse {
  JsonRpcResponse(
    jsonrpc: "2.0",
    result: option.Some(result),
    error: option.None,
    id: option.Some(id),
  )
}

/// Create an error response.
pub fn make_error(code: Int, message: String, id: option.Option(Int)) -> JsonRpcResponse {
  JsonRpcResponse(
    jsonrpc: "2.0",
    result: option.None,
    error: option.Some(JsonRpcError(
      code: code,
      message: message,
      data: option.None,
    )),
    id: id,
  )
}

/// Create an error response with additional data.
pub fn make_error_with_data(
  code: Int,
  message: String,
  data: json.Json,
  id: option.Option(Int),
) -> JsonRpcResponse {
  JsonRpcResponse(
    jsonrpc: "2.0",
    result: option.None,
    error: option.Some(JsonRpcError(
      code: code,
      message: message,
      data: option.Some(data),
    )),
    id: id,
  )
}

/// Create a parse error response.
pub fn parse_error_response(id: option.Option(Int)) -> JsonRpcResponse {
  make_error(parse_error, "Parse error", id)
}

/// Create an invalid request error response.
pub fn invalid_request_response(id: option.Option(Int)) -> JsonRpcResponse {
  make_error(invalid_request, "Invalid Request", id)
}

/// Create a method not found error response.
pub fn method_not_found_response(method: String, id: option.Option(Int)) -> JsonRpcResponse {
  make_error(method_not_found, "Method not found: " <> method, id)
}

/// Create an invalid params error response.
pub fn invalid_params_response(message: String, id: option.Option(Int)) -> JsonRpcResponse {
  make_error(invalid_params, "Invalid params: " <> message, id)
}

/// Create an internal error response.
pub fn internal_error_response(message: String, id: option.Option(Int)) -> JsonRpcResponse {
  make_error(internal_error, "Internal error: " <> message, id)
}

// ── Method Dispatcher ───────────────────────────────────────────────────────

/// A function that handles a JSON-RPC request and returns a response.
pub type MethodHandler =
  fn(JsonRpcRequest) -> JsonRpcResponse

/// The method dispatcher that maps method names to handler functions.
pub type MethodDispatcher {
  MethodDispatcher(
    handlers: dict.Dict(String, MethodHandler),
    default: option.Option(MethodHandler),
  )
}

/// Create a new empty method dispatcher.
pub fn new_dispatcher() -> MethodDispatcher {
  MethodDispatcher(handlers: dict.new(), default: option.None)
}

/// Register a handler for a specific method.
pub fn dispatcher_on(
  dispatcher: MethodDispatcher,
  method: String,
  handler: MethodHandler,
) -> MethodDispatcher {
  MethodDispatcher(
    ..dispatcher,
    handlers: dict.insert(dispatcher.handlers, method, handler),
  )
}

/// Set a default handler for unknown methods.
pub fn dispatcher_default(
  dispatcher: MethodDispatcher,
  handler: MethodHandler,
) -> MethodDispatcher {
  MethodDispatcher(..dispatcher, default: option.Some(handler))
}

/// Dispatch a request to the appropriate handler.
pub fn dispatch(
  dispatcher: MethodDispatcher,
  request: JsonRpcRequest,
) -> JsonRpcResponse {
  case dict.get(dispatcher.handlers, request.method) {
    Ok(handler) -> handler(request)
    Error(Nil) -> {
      case dispatcher.default {
        option.Some(default_handler) -> default_handler(request)
        option.None ->
          method_not_found_response(request.method, request.id)
      }
    }
  }
}

// ── Built-in Handlers ───────────────────────────────────────────────────────

/// Context shared by all built-in handlers.
pub type ServerContext {
  ServerContext(
    sessions: dict.Dict(String, json.Json),
    active_session: option.Option(String),
    agent_state: String,
    current_model: String,
    available_models: list.List(#(String, String)),
    output_channel: option.Option(fn(String) -> Nil),
  )
}

/// Create a default server context.
pub fn default_context() -> ServerContext {
  ServerContext(
    sessions: dict.new(),
    active_session: option.None,
    agent_state: "idle",
    current_model: "gpt-4o",
    available_models: [
      #("gpt-4o", "GPT-4o"),
      #("gpt-4o-mini", "GPT-4o Mini"),
      #("claude-3.5-sonnet", "Claude 3.5 Sonnet"),
      #("gemini-2.5-pro", "Gemini 2.5 Pro"),
    ],
    output_channel: option.None,
  )
}

/// Create a dispatcher with all built-in method handlers.
pub fn built_in_dispatcher(context: ServerContext) -> MethodDispatcher {
  new_dispatcher()
  |> dispatcher_on("session/start", session_start_handler(context))
  |> dispatcher_on("session/list", session_list_handler(context))
  |> dispatcher_on("agent/prompt", agent_prompt_handler(context))
  |> dispatcher_on("agent/abort", agent_abort_handler(context))
  |> dispatcher_on("agent/state", agent_state_handler(context))
  |> dispatcher_on("session/compact", session_compact_handler(context))
  |> dispatcher_on("model/set", model_set_handler(context))
  |> dispatcher_on("model/list", model_list_handler(context))
  |> dispatcher_on("tools/list", tools_list_handler(context))
}

/// Handler for `session/start` - creates a new session.
fn session_start_handler(ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let session_id = generate_request_id()
    let model =
      request.params
      |> json.field("model")
      |> json.decode_string
      |> result.unwrap(ctx.current_model)

    let session_data = json.object([
      #("id", json.string(session_id)),
      #("model", json.string(model)),
      #("messages", json.array([])),
      #("created_at", json.int(erlang.system_time(erlang.Millisecond))),
    ])

    let result = json.object([
      #("session_id", json.string(session_id)),
      #("model", json.string(model)),
    ])

    make_result(result, option.unwrap(request.id, 0))
  }
}

/// Handler for `session/list` - lists all sessions.
fn session_list_handler(_ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let sessions =
      _ctx.sessions
      |> dict.to_list
      |> list.map(fn(pair) {
        let #(key, value) = pair
        json.object([
          #("id", json.string(key)),
          #("model", json.field(value, "model")),
        ])
      })

    let result = json.object([
      #("sessions", json.array(sessions)),
      #("active", case _ctx.active_session {
        option.Some(id) -> json.string(id)
        option.None -> json.null()
      }),
    ])

    make_result(result, option.unwrap(request.id, 0))
  }
}

/// Handler for `agent/prompt` - sends a prompt to the agent.
fn agent_prompt_handler(ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let prompt_text =
      request.params
      |> json.field("prompt")
      |> json.decode_string

    case prompt_text {
      Ok(text) -> {
        let result = json.object([
          #("status", json.string("streaming")),
          #("message", json.string("Agent is processing your prompt. Events will be streamed as notifications.")),
        ])
        make_result(result, option.unwrap(request.id, 0))
      }
      Error(_) -> {
        invalid_params_response("Missing or invalid 'prompt' parameter", request.id)
      }
    }
  }
}

/// Handler for `agent/abort` - aborts the current agent run.
fn agent_abort_handler(_ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let result = json.object([
      #("status", json.string("idle")),
      #("message", json.string("Agent run aborted")),
    ])
    make_result(result, option.unwrap(request.id, 0))
  }
}

/// Handler for `agent/state` - returns the current agent state.
fn agent_state_handler(ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let result = json.object([
      #("state", json.string(ctx.agent_state)),
      #("model", json.string(ctx.current_model)),
      #("session", case ctx.active_session {
        option.Some(id) -> json.string(id)
        option.None -> json.null()
      }),
    ])
    make_result(result, option.unwrap(request.id, 0))
  }
}

/// Handler for `session/compact` - compacts the conversation history.
fn session_compact_handler(ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let result = json.object([
      #("status", json.string("ok")),
      #("message", json.string("Conversation history compacted")),
    ])
    make_result(result, option.unwrap(request.id, 0))
  }
}

/// Handler for `model/set` - changes the active model.
fn model_set_handler(ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let model_id =
      request.params
      |> json.field("model")
      |> json.decode_string

    case model_id {
      Ok(id) -> {
        let is_valid =
          ctx.available_models
          |> list.any(fn(m) { m.0 == id })

        case is_valid {
          True -> {
            let model_name =
              ctx.available_models
              |> list.find(fn(m) { m.0 == id })
              |> result.map(fn(m) { m.1 })
              |> result.unwrap(id)

            let result = json.object([
              #("model", json.string(id)),
              #("name", json.string(model_name)),
              #("status", json.string("ok")),
            ])
            make_result(result, option.unwrap(request.id, 0))
          }
          False -> {
            invalid_params_response(
              "Unknown model: " <> id <> ". Available: "
              <> string.join(
                list.map(ctx.available_models, fn(m) { m.0 }),
                ", ",
              ),
              request.id,
            )
          }
        }
      }
      Error(_) -> {
        invalid_params_response("Missing or invalid 'model' parameter", request.id)
      }
    }
  }
}

/// Handler for `model/list` - lists available models.
fn model_list_handler(ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let models =
      ctx.available_models
      |> list.map(fn(pair) {
        let #(id, name) = pair
        json.object([
          #("id", json.string(id)),
          #("name", json.string(name)),
        ])
      })

    let result = json.object([
      #("models", json.array(models)),
      #("current", json.string(ctx.current_model)),
    ])
    make_result(result, option.unwrap(request.id, 0))
  }
}

/// Handler for `tools/list` - lists available tools.
fn tools_list_handler(_ctx: ServerContext) -> MethodHandler {
  fn(request: JsonRpcRequest) -> JsonRpcResponse {
    let tools = [
      json.object([#("name", json.string("read_file")), #("description", json.string("Read a file from the filesystem"))]),
      json.object([#("name", json.string("write_file")), #("description", json.string("Write content to a file"))]),
      json.object([#("name", json.string("edit_file")), #("description", json.string("Edit a file with find-and-replace"))]),
      json.object([#("name", json.string("grep")), #("description", json.string("Search for a pattern in files"))]),
      json.object([#("name", json.string("shell")), #("description", json.string("Execute a shell command"))]),
      json.object([#("name", json.string("sub_agent")), #("description", json.string("Spawn a sub-agent for a subtask"))]),
      json.object([#("name", json.string("tasks")), #("description", json.string("Manage tasks"))]),
      json.object([#("name", json.string("use_skill")), #("description", json.string("Load and use a skill"))]),
      json.object([#("name", json.string("ask_user")), #("description", json.string("Ask the user for input"))]),
    ]
    let result = json.object([#("tools", json.array(tools))])
    make_result(result, option.unwrap(request.id, 0))
  }
}

// ── Server Loop ─────────────────────────────────────────────────────────────

/// Run the JSON-RPC server loop. Reads lines from stdin, dispatches them,
/// and writes responses to stdout.
///
/// This is the primary entry point for the JSON-RPC server. It runs
/// indefinitely until it encounters an EOF or an error.
pub fn server_loop(dispatcher: MethodDispatcher) {
  server_loop_inner(dispatcher)
}

fn server_loop_inner(dispatcher: MethodDispatcher) {
  case read_stdin_line() {
    Ok(line) -> {
      let trimmed = string.trim(line)
      case trimmed {
        "" -> server_loop_inner(dispatcher)
        _ -> {
          let response = handle_request(dispatcher, trimmed)
          write_stdout(encode_response(response))
          server_loop_inner(dispatcher)
        }
      }
    }
    Error(_) -> Nil
  }
}

/// Handle a single request line and return a response.
/// This is useful for testing or embedding the server in a different context.
pub fn handle_request(dispatcher: MethodDispatcher, line: String) -> JsonRpcResponse {
  case parse_request(line) {
    Ok(request) -> dispatch(dispatcher, request)
    Error(msg) -> {
      // Try to extract the id for the error response
      case json.decode(string.trim(line)) {
        Ok(json_val) -> {
          let id =
            case json.field(json_val, "id") {
              json.Null -> option.None
              json.Int(i) -> option.Some(i)
              _ -> option.None
            }
          parse_error_response(id)
        }
        Error(_) -> parse_error_response(option.None)
      }
    }
  }
}

/// Process a batch of requests (newline-delimited JSON).
pub fn handle_batch(
  dispatcher: MethodDispatcher,
  input: String,
) -> String {
  input
  |> string.split("\n")
  |> list.filter(fn(line) { string.trim(line) != "" })
  |> list.map(fn(line) {
    let response = handle_request(dispatcher, line)
    encode_response(response)
  })
  |> string.join("")
}

// ── STDIO Functions ─────────────────────────────────────────────────────────

/// Read a single line from stdin.
@external(erlang, "glas_core_json_rpc", "read_line")
fn read_stdin_line() -> Result(String, Nil)

/// Write a string to stdout.
@external(erlang, "glas_core_json_rpc", "write_line")
fn write_stdout(line: String) -> Nil

/// Flush stdout to ensure output is sent immediately.
@external(erlang, "io", "format")
fn io_format(format_string: String, args: List(dynamic.Dynamic)) -> Nil

// ── Utility ─────────────────────────────────────────────────────────────────

/// Generate a unique request/correlation ID.
fn generate_request_id() -> String {
  let ts = erlang.system_time(erlang.Millisecond)
  let rand = erlang.unique_integer([erlang.Positive])
  int.to_string(ts) <> "-" <> int.to_string(rand)
}

// ── JSON-RPC Client Helpers ─────────────────────────────────────────────────

/// Create a JSON-RPC request JSON object.
pub fn request_json(method: String, params: json.Json, id: Int) -> json.Json {
  json.object([
    #("jsonrpc", json.string("2.0")),
    #("method", json.string(method)),
    #("params", params),
    #("id", json.int(id)),
  ])
}

/// Create a JSON-RPC request string.
pub fn request_string(method: String, params: json.Json, id: Int) -> String {
  request_json(method, params, id)
  |> json.to_string
  |> fn(s) { s <> "\n" }
}

/// Create a JSON-RPC notification JSON object.
pub fn notification_json(method: String, params: json.Json) -> json.Json {
  json.object([
    #("jsonrpc", json.string("2.0")),
    #("method", json.string(method)),
    #("params", params),
  ])
}

/// Create a JSON-RPC notification string.
pub fn notification_string(method: String, params: json.Json) -> String {
  notification_json(method, params)
  |> json.to_string
  |> fn(s) { s <> "\n" }
}

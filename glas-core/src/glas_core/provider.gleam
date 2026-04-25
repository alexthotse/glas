import gleam/json
import gleam/dict
import gleam/list
import gleam/string
import gleam/result
import gleam/option
import glas_core/message.{type Message, type StreamEvent, Role}
import glas_core/agent.{type AgentConfig}

// ── Types ────────────────────────────────────────────────────────────────────

/// Information about an available LLM model.
pub type Model {
  Model(
    id: String,
    name: String,
    max_context: Int,
  )
}

/// Configuration for connecting to an LLM provider.
pub type ProviderConfig {
  ProviderConfig(
    api_url: String,
    api_key: String,
    headers: List(#(String, String)),
  )
}

/// An LLM provider with model information and a chat function.
/// The chat function takes a list of messages and agent configuration,
/// and returns a list of stream events representing the response.
pub type Provider {
  Provider(
    name: String,
    models: List(Model),
    config: ProviderConfig,
    chat: fn(List(Message), AgentConfig) -> Result(List(StreamEvent), String),
  )
}

/// A parsed tool call from the LLM response.
pub type ToolCall {
  ToolCall(
    name: String,
    arguments: String,
    tool_id: String,
  )
}

// ── Built-in Models ─────────────────────────────────────────────────────────

/// GitHub Copilot's default model.
pub fn gpt_4o() -> Model {
  Model(id: "gpt-4o", name: "GPT-4o", max_context: 128_000)
}

/// GitHub Copilot's large context model.
pub fn gpt_4o_mini() -> Model {
  Model(id: "gpt-4o-mini", name: "GPT-4o Mini", max_context: 128_000)
}

/// Claude 3.5 Sonnet (available via Copilot).
pub fn claude_3_5_sonnet() -> Model {
  Model(id: "claude-3.5-sonnet", name: "Claude 3.5 Sonnet", max_context: 200_000)
}

/// Gemini 2.5 Pro (available via Copilot).
pub fn gemini_2_5_pro() -> Model {
  Model(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro", max_context: 1_000_000)
}

/// The default list of Copilot models.
pub fn default_models() -> List(Model) {
  [gpt_4o(), gpt_4o_mini(), claude_3_5_sonnet(), gemini_2_5_pro()]
}

// ── Provider Constructors ───────────────────────────────────────────────────

/// Create a GitHub Copilot provider with the given API key.
/// The provider uses the Copilot chat completions endpoint and supports
/// Server-Sent Events (SSE) streaming.
pub fn copilot_provider(api_key: String) -> Provider {
  Provider(
    name: "copilot",
    models: default_models(),
    config: ProviderConfig(
      api_url: "https://api.githubcopilot.com/chat/completions",
      api_key: api_key,
      headers: [
        #("Authorization", "Bearer " <> api_key),
        #("Content-Type", "application/json"),
        #("Accept", "text/event-stream"),
        #("X-Request-Id", generate_request_id()),
        #("Editor-Version", "glas/0.1.0"),
        #("User-Agent", "Glas/0.1.0"),
      ],
    ),
    chat: fn(messages, config) {
      copilot_chat(api_key, messages, config)
    },
  )
}

/// Create a custom provider with the given configuration.
pub fn custom_provider(
  name: String,
  api_url: String,
  api_key: String,
  models: List(Model),
) -> Provider {
  Provider(
    name: name,
    models: models,
    config: ProviderConfig(
      api_url: api_url,
      api_key: api_key,
      headers: [
        #("Authorization", "Bearer " <> api_key),
        #("Content-Type", "application/json"),
      ],
    ),
    chat: fn(messages, config) {
      generic_chat(api_url, api_key, messages, config)
    },
  )
}

// ── Chat Request Building ───────────────────────────────────────────────────

/// Build the JSON request body for a Copilot chat completion.
/// This constructs the OpenAI-compatible API request format.
pub fn build_chat_request(
  messages: List(Message),
  config: AgentConfig,
  model: String,
) -> json.Json {
  let msg_json =
    messages
    |> list.map(fn(msg) {
      let role = role_to_api_string(msg.role)
      let content = message_content_to_json(msg.content)
      json.object([
        #("role", json.string(role)),
        #("content", content),
      ])
    })

  json.object([
    #("model", json.string(model)),
    #("messages", json.array(msg_json)),
    #("temperature", json.float(config.temperature)),
    #("max_tokens", json.int(config.max_tokens)),
    #("stream", json.bool(True)),
    #("stream_options", json.object([
      #("include_usage", json.bool(True)),
    ])),
  ])
}

/// Build a chat request that includes tool definitions.
pub fn build_chat_request_with_tools(
  messages: List(Message),
  config: AgentConfig,
  model: String,
  tool_definitions: List(json.Json),
) -> json.Json {
  let base = build_chat_request(messages, config, model)
  // Append tools to the base request
  json.object([
    #("model", json.field(base, "model")),
    #("messages", json.field(base, "messages")),
    #("temperature", json.field(base, "temperature")),
    #("max_tokens", json.field(base, "max_tokens")),
    #("stream", json.field(base, "stream")),
    #("stream_options", json.field(base, "stream_options")),
    #("tools", json.array(tool_definitions)),
    #("tool_choice", json.string("auto")),
  ])
}

/// Convert message content items to a JSON value for the API.
fn message_content_to_json(content: List(glas_core/message.Content)) -> json.Json {
  case content {
    [glas_core/message.Text(t)] -> json.string(t)
    _ ->
      json.array(
        content
        |> list.map(fn(c) {
          case c {
            glas_core/message.Text(t) ->
              json.object([#("type", json.string("text")), #("text", json.string(t))])
            glas_core/message.Thinking(t) ->
              json.object([#("type", json.string("thinking")), #("text", json.string(t))])
            glas_core/message.ToolCall(name, arguments) ->
              json.object([
                #("type", json.string("tool_use")),
                #("id", json.string("")),
                #("name", json.string(name)),
                #("input", json.string(arguments)),
              ])
            glas_core/message.ToolResult(tool_id, content) ->
              json.object([
                #("type", json.string("tool_result")),
                #("tool_use_id", json.string(tool_id)),
                #("content", json.string(content)),
              ])
          }
        }),
      )
  }
}

/// Convert a Role to the API string format.
fn role_to_api_string(role: Role) -> String {
  case role {
    Role.System -> "system"
    Role.User -> "user"
    Role.Assistant -> "assistant"
    Role.Tool -> "tool"
  }
}

// ── SSE Parsing ─────────────────────────────────────────────────────────────

/// Parse a single SSE line into a StreamEvent.
/// Handles `data: ` prefixed lines and JSON payload extraction.
pub fn parse_sse_line(line: String) -> Result(StreamEvent, String) {
  let trimmed = string.trim(line)

  case trimmed {
    "" -> Error("Empty SSE line")
    ": " <> _comment -> Error("SSE comment (ignored)")
    "data: " <> data -> parse_sse_data(data)
    "data:" <> data -> parse_sse_data(string.trim(data))
    "event: " <> event_name ->
      Error("SSE event type received: " <> event_name)
    _ -> Error("Invalid SSE line format: " <> trimmed)
  }
}

/// Parse the data payload of an SSE line.
fn parse_sse_data(data: String) -> Result(StreamEvent, String) {
  case data {
    "[DONE]" -> Ok(glas_core/message.End)
    _ ->
      case json.decode(data) {
        Ok(json_val) -> parse_sse_json(json_val)
        Error(_) -> Error("Invalid JSON in SSE data: " <> data)
      }
  }
}

/// Parse the JSON object from an SSE data payload into a StreamEvent.
fn parse_sse_json(json_val: json.Json) -> Result(StreamEvent, String) {
  // Check for error responses
  case json.field(json_val, "error") {
    json.Null -> Nil
    error_json -> {
      let msg =
        error_json
        |> json.decode_string
        |> result.unwrap("Unknown error")
      return Error("API error: " <> msg)
    }
  }

  // Parse the choices array
  case json.field(json_val, "choices") {
    json.Array(choices) -> {
      case choices {
        [] -> Ok(glas_core/message.End)
        [first_choice | _] -> parse_delta(first_choice)
        _ -> parse_delta(list.first(choices) |> option.unwrap(json.Null))
      }
    }
    _ -> Ok(glas_core/message.End)
  }
}

/// Parse a single choice delta from the SSE response.
fn parse_delta(choice: json.Json) -> Result(StreamEvent, String) {
  let delta = json.field(choice, "delta")

  // Check for finish_reason
  let finish_reason =
    json.field(choice, "finish_reason")
    |> json.decode_string
    |> result.unwrap("")

  case finish_reason {
    "stop" | "end_turn" -> Ok(glas_core/message.End)
    "tool_calls" -> Ok(glas_core/message.End)
    _ -> Nil
  }

  // Parse content delta
  case json.field(delta, "content") {
    json.String(text) if text != "" ->
      Ok(glas_core/message.MessageDelta(text: text))
    _ -> Nil
  }

  // Parse reasoning/thinking delta
  case json.field(delta, "reasoning") {
    json.String(text) if text != "" ->
      Ok(glas_core/message.ThinkingDelta(text: text))
    _ -> Nil
  }

  // Parse reasoning_content (Claude format)
  case json.field(delta, "reasoning_content") {
    json.String(text) if text != "" ->
      Ok(glas_core/message.ThinkingDelta(text: text))
    _ -> Nil
  }

  // Parse tool_calls delta
  case json.field(delta, "tool_calls") {
    json.Array(tool_calls) -> {
      case tool_calls {
        [] -> Error("Empty tool_calls array")
        [first | _] -> parse_tool_call_delta(first)
        _ -> parse_tool_call_delta(list.first(tool_calls) |> option.unwrap(json.Null))
      }
    }
    _ -> Error("No parseable content in delta")
  }
}

/// Parse a tool call delta from the SSE response.
fn parse_tool_call_delta(tool_call: json.Json) -> Result(StreamEvent, String) {
  let index =
    json.field(tool_call, "index")
    |> json.decode_int
    |> result.unwrap(0)

  let tool_id =
    json.field(tool_call, "id")
    |> json.decode_string
    |> result.unwrap("")

  let function = json.field(tool_call, "function")
  let name =
    json.field(function, "name")
    |> json.decode_string
    |> result.unwrap("")

  let arguments =
    json.field(function, "arguments")
    |> json.decode_string
    |> result.unwrap("")

  case name, arguments {
    "", _ -> Error("Tool call delta missing name")
    _, "" -> Ok(glas_core/message.ToolCallStart(name: name))
    _, _ ->
      Ok(glas_core/message.ToolCallEnd(
        name: name,
        tool_id: tool_id <> "-" <> int.to_string(index),
      ))
  }
}

// ── Response Processing ─────────────────────────────────────────────────────

/// Process a complete SSE response body into a list of StreamEvents.
pub fn stream_response(body: String) -> List(StreamEvent) {
  body
  |> string.split("\n")
  |> list.map(string.trim)
  |> list.filter(fn(line) { line != "" && !string.starts_with(line, ":") })
  |> list.filter_map(fn(line) {
    case parse_sse_line(line) {
      Ok(event) -> option.Some(event)
      Error(_) -> option.None
    }
  })
}

// ── HTTP Chat Functions ─────────────────────────────────────────────────────

/// Execute a chat completion request against the GitHub Copilot API.
/// This is the primary chat function used by the Copilot provider.
fn copilot_chat(
  api_key: String,
  messages: List(Message),
  config: AgentConfig,
) -> Result(List(StreamEvent), String) {
  let model = config.model
  let request_body = build_chat_request(messages, config, model)

  // In a full implementation, this would use gleam_http to make the
  // actual HTTP request. The response would be streamed via SSE.
  //
  // let assert Ok(request) = http_builder.new()
  //   |> http_builder.set_method(http.Post)
  //   |> http_builder.set_url("https://api.githubcopilot.com/chat/completions")
  //   |> http_builder.set_header("Authorization", "Bearer " <> api_key)
  //   |> http_builder.set_header("Content-Type", "application/json")
  //   |> http_builder.set_body(json.to_string(request_body))
  //   |> http_builder.build()
  //
  // case httpc.send(request) {
  //   Ok(response) -> Ok(stream_response(response.body))
  //   Error(err) -> Error("HTTP error: " <> err)
  // }
  //
  // For the gleam_http integration:
  let headers = [
    #("Authorization", "Bearer " <> api_key),
    #("Content-Type", "application/json"),
    #("Accept", "text/event-stream"),
    #("X-Request-Id", generate_request_id()),
    #("Editor-Version", "glas/0.1.0"),
    #("User-Agent", "Glas/0.1.0"),
  ]

  let body_string = json.to_string(request_body)

  case erlang_http_post(
    "https://api.githubcopilot.com/chat/completions",
    headers,
    body_string,
  ) {
    Ok(response_body) -> Ok(stream_response(response_body))
    Error(msg) -> Error(msg)
  }
}

/// Execute a chat completion request against a generic API endpoint.
fn generic_chat(
  api_url: String,
  api_key: String,
  messages: List(Message),
  config: AgentConfig,
) -> Result(List(StreamEvent), String) {
  let request_body = build_chat_request(messages, config, config.model)

  let headers = [
    #("Authorization", "Bearer " <> api_key),
    #("Content-Type", "application/json"),
  ]

  let body_string = json.to_string(request_body)

  case erlang_http_post(api_url, headers, body_string) {
    Ok(response_body) -> Ok(stream_response(response_body))
    Error(msg) -> Error(msg)
  }
}

// ── Utility Functions ───────────────────────────────────────────────────────

/// Generate a unique request ID for API calls.
fn generate_request_id() -> String {
  let ts = erlang.system_time(erlang.Millisecond)
  let rand = erlang.unique_integer([erlang.Positive])
  "req-" <> int.to_string(ts) <> "-" <> int.to_string(rand)
}

/// Find a model by its ID in a provider's model list.
pub fn find_model(provider: Provider, model_id: String) -> Result(Model, String) {
  case list.find(provider.models, fn(m) { m.id == model_id }) {
    Ok(model) -> Ok(model)
    Error(Nil) -> Error("Model not found: " <> model_id)
  }
}

/// Check if a provider supports a given model.
pub fn has_model(provider: Provider, model_id: String) -> Bool {
  case find_model(provider, model_id) {
    Ok(_) -> True
    Error(_) -> False
  }
}

// ── External HTTP Functions ─────────────────────────────────────────────────

/// Make an HTTP POST request via Erlang's httpc.
/// Returns the response body on success or an error message on failure.
@external(erlang, "glas_core_provider", "http_post")
fn erlang_http_post(
  url: String,
  headers: List(#(String, String)),
  body: String,
) -> Result(String, String)

// ── Tool Execution Result Helpers ───────────────────────────────────────────

/// Extract tool calls from a list of stream events.
/// Returns a list of parsed tool calls with name, arguments, and ID.
pub fn extract_tool_calls(events: List(StreamEvent)) -> List(ToolCall) {
  let tool_calls = list.filter_map(fn(event) {
    case event {
      glas_core/message.ToolCallEnd(name, tool_id) ->
        option.Some(ToolCall(name: name, arguments: "", tool_id: tool_id))
      _ -> option.None
    }
  }, events)

  let tool_call_deltas = list.filter_map(fn(event) {
    case event {
      glas_core/message.ToolCallDelta(arguments) ->
        option.Some(arguments)
      _ -> option.None
    }
  }, events)

  // Merge deltas into the corresponding tool calls
  case tool_calls, tool_call_deltas {
    [call], [delta] ->
      [ToolCall(name: call.name, arguments: delta, tool_id: call.tool_id)]
    calls, deltas -> {
      // Simple merge: distribute deltas across calls
      calls
      |> list.map_with_index(fn(call, idx) {
        let args = list.at(deltas, idx) |> result.unwrap("")
        ToolCall(name: call.name, arguments: args, tool_id: call.tool_id)
      })
    }
  }
}

/// Combine stream events into a single text response.
pub fn events_to_text(events: List(StreamEvent)) -> String {
  events
  |> list.filter_map(fn(event) {
    case event {
      glas_core/message.MessageDelta(text: t) -> option.Some(t)
      _ -> option.None
    }
  })
  |> string.join("")
}

/// Combine stream events into thinking text.
pub fn events_to_thinking(events: List(StreamEvent)) -> String {
  events
  |> list.filter_map(fn(event) {
    case event {
      glas_core/message.ThinkingDelta(text: t) -> option.Some(t)
      _ -> option.None
    }
  })
  |> string.join("")
}

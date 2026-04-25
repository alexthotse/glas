//// Glas Core - Agent engine, tool implementations, and JSON-RPC server for Glas.
////
//// This module re-exports the public API of the glas-core package.
//// Import `glas_core` to access all core types and functions.

import glas_core/agent
import glas_core/provider
import glas_core/tool
import glas_core/json_rpc
import glas_core/session
import glas_core/message

// ── Type Re-exports ──────────────────────────────────────────────────────────

/// The possible states of the agent's finite state machine.
pub type AgentState {
  agent.Idle
  agent.Running
  agent.Streaming
  agent.ExecutingTools
}

/// Configuration options for the agent.
pub type AgentConfig {
  agent.AgentConfig(
    model: String,
    temperature: Float,
    max_tokens: Int,
    system_prompt: String,
  )
}

/// Messages that can be sent to the agent actor.
pub type AgentMsg {
  agent.Prompt(String)
  agent.Abort
  agent.StreamChunk(message.StreamEvent)
  agent.ToolResultReceived(tool_id: String, content: String)
  agent.SetConfig(AgentConfig)
  agent.GetState
  agent.Compact
  agent.Shutdown
}

/// Events emitted during a streaming LLM response.
pub type StreamEvent {
  message.Start
  message.MessageDelta(text: String)
  message.ThinkingDelta(text: String)
  message.ToolCallStart(name: String)
  message.ToolCallDelta(arguments: String)
  message.ToolCallEnd(name: String, tool_id: String)
  message.ToolResult(tool_id: String, content: String)
  message.End
  message.Error(String)
}

/// A conversation message with metadata.
pub type Message {
  message.Message(
    id: String,
    role: message.Role,
    content: List(message.Content),
    model: String,
    created_at: Int,
  )
}

/// The role of a participant in a conversation.
pub type Role {
  message.System
  message.User
  message.Assistant
  message.Tool
}

/// The content of a message.
pub type Content {
  message.Text(String)
  message.Thinking(String)
  message.ToolCall(name: String, arguments: String)
  message.ToolResult(tool_id: String, content: String)
}

/// An LLM provider with model information and a chat function.
pub type Provider {
  provider.Provider(
    name: String,
    models: List(provider.Model),
    config: provider.ProviderConfig,
    chat: fn(List(Message), AgentConfig) -> Result(List(StreamEvent), String),
  )
}

/// Information about an available LLM model.
pub type Model {
  provider.Model(
    id: String,
    name: String,
    max_context: Int,
  )
}

/// Configuration for connecting to an LLM provider.
pub type ProviderConfig {
  provider.ProviderConfig(
    api_url: String,
    api_key: String,
    headers: List(#(String, String)),
  )
}

/// A tool that can be invoked by the agent.
pub type Tool {
  tool.Tool(
    name: String,
    description: String,
    parameters: tool.JsonSchema,
    execute: fn(gleam/dict.Dict(String, gleam/json.Json), tool.ToolContext) -> Result(String, String),
  )
}

/// A JSON Schema representation for tool parameter descriptions.
pub type JsonSchema {
  tool.JsonSchema(
    type_: String,
    properties: gleam/dict.Dict(String, JsonSchema),
    required: List(String),
    description: String,
  )
}

/// Context provided to tool execution functions.
pub type ToolContext {
  tool.ToolContext(
    working_directory: String,
    session_id: String,
  )
}

/// A conversation session that tracks messages, model, and configuration.
pub type Session {
  session.Session(
    id: String,
    messages: List(Message),
    created_at: Int,
    updated_at: Int,
    model: String,
    config: AgentConfig,
  )
}

/// An in-memory store for managing multiple sessions.
pub type SessionStore {
  session.SessionStore(
    sessions: gleam/dict.Dict(String, Session),
    active_session: gleam/option.Option(String),
  )
}

/// A JSON-RPC 2.0 request.
pub type JsonRpcRequest {
  json_rpc.JsonRpcRequest(
    jsonrpc: String,
    method: String,
    params: gleam/json.Json,
    id: gleam/option.Option(Int),
  )
}

/// A JSON-RPC 2.0 response.
pub type JsonRpcResponse {
  json_rpc.JsonRpcResponse(
    jsonrpc: String,
    result: gleam/option.Option(gleam/json.Json),
    error: gleam/option.Option(json_rpc.JsonRpcError),
    id: gleam/option.Option(Int),
  )
}

/// A JSON-RPC 2.0 error object.
pub type JsonRpcError {
  json_rpc.JsonRpcError(
    code: Int,
    message: String,
    data: gleam/option.Option(gleam/json.Json),
  )
}

/// A JSON-RPC 2.0 notification.
pub type JsonRpcNotification {
  json_rpc.JsonRpcNotification(
    jsonrpc: String,
    method: String,
    params: gleam/json.Json,
  )
}

/// The method dispatcher that maps method names to handler functions.
pub type MethodDispatcher {
  json_rpc.MethodDispatcher(
    handlers: gleam/dict.Dict(String, json_rpc.MethodHandler),
    default: gleam/option.Option(json_rpc.MethodHandler),
  )
}

/// Server context shared by JSON-RPC handlers.
pub type ServerContext {
  json_rpc.ServerContext(
    sessions: gleam/dict.Dict(String, gleam/json.Json),
    active_session: gleam/option.Option(String),
    agent_state: String,
    current_model: String,
    available_models: List(#(String, String)),
    output_channel: gleam/option.Option(fn(String) -> Nil),
  )
}

// ── Function Re-exports ──────────────────────────────────────────────────────

/// Start the agent actor with the given configuration.
pub fn start(config: AgentConfig) {
  agent.start_link(config)
}

/// Start an agent with full configuration including provider and tools.
pub fn start_full(
  config: AgentConfig,
  provider: gleam/option.Option(Provider),
  tools: List(Tool),
  session_id: String,
) {
  agent.start_full(config, provider, tools, session_id)
}

/// Create a default agent configuration.
pub fn default_config() -> AgentConfig {
  agent.default_config()
}

/// Get the default set of tools available to the agent.
pub fn default_tools() -> List(Tool) {
  tool.default_tools()
}

/// Create a GitHub Copilot provider with the given API key.
pub fn copilot_provider(api_key: String) -> Provider {
  provider.copilot_provider(api_key)
}

/// Create a custom provider.
pub fn custom_provider(
  name: String,
  api_url: String,
  api_key: String,
  models: List(Model),
) -> Provider {
  provider.custom_provider(name, api_url, api_key, models)
}

/// Find a tool by name from a list of tools.
pub fn find_tool(name: String, tools: List(Tool)) -> Result(Tool, String) {
  tool.find_tool(name, tools)
}

/// Generate tool definitions as JSON objects for sending to the LLM.
pub fn tool_definitions_json(tools: List(Tool)) -> List(gleam/json.Json) {
  tool.tool_definitions_json(tools)
}

/// Create a new session with the given model and configuration.
pub fn new_session(model: String, config: AgentConfig) -> Session {
  session.new_session(model, config)
}

/// Add a message to a session.
pub fn add_message(sess: Session, msg: Message) -> Session {
  session.add_message(sess, msg)
}

/// Compact the messages in a session.
pub fn compact_messages(
  sess: Session,
  summary: String,
  keep_recent count: Int,
) -> Session {
  session.compact_messages(sess, summary, count)
}

/// Create a new empty session store.
pub fn store_create() -> SessionStore {
  session.store_create()
}

/// Add a session to the store.
pub fn store_add(store: SessionStore, sess: Session) -> SessionStore {
  session.store_add(store, sess)
}

/// Get a session by ID from the store.
pub fn store_get(
  store: SessionStore,
  id: String,
) -> Result(Session, String) {
  session.store_get(store, id)
}

/// Get the active session from the store.
pub fn store_active(store: SessionStore) -> Result(Session, String) {
  session.store_active(store)
}

/// List all sessions in the store.
pub fn store_list(store: SessionStore) -> List(Session) {
  session.store_list(store)
}

/// Create a new user message.
pub fn new_user_message(text: String, model: String) -> Message {
  message.new_user_message(text, model)
}

/// Create a new assistant message.
pub fn new_assistant_message(
  content: List(Content),
  model: String,
) -> Message {
  message.new_assistant_message(content, model)
}

/// Create a new system message.
pub fn new_system_message(text: String) -> Message {
  message.new_system_message(text)
}

/// Convert a Role to a string.
pub fn role_to_string(role: Role) -> String {
  message.role_to_string(role)
}

/// Parse a string into a Role.
pub fn string_to_role(string: String) -> Result(Role, String) {
  message.string_to_role(string)
}

/// Create a JSON-RPC method dispatcher with built-in handlers.
pub fn built_in_dispatcher(context: ServerContext) -> MethodDispatcher {
  json_rpc.built_in_dispatcher(context)
}

/// Create a default server context.
pub fn default_server_context() -> ServerContext {
  json_rpc.default_context()
}

/// Run the JSON-RPC server loop on stdin/stdout.
pub fn json_rpc_server_loop(dispatcher: MethodDispatcher) {
  json_rpc.server_loop(dispatcher)
}

/// Parse a JSON-RPC request string.
pub fn parse_json_rpc_request(
  line: String,
) -> Result(JsonRpcRequest, String) {
  json_rpc.parse_request(line)
}

/// Encode a JSON-RPC response to a string.
pub fn encode_json_rpc_response(response: JsonRpcResponse) -> String {
  json_rpc.encode_response(response)
}

/// Create a JSON-RPC success response.
pub fn make_json_rpc_result(
  result: gleam/json.Json,
  id: Int,
) -> JsonRpcResponse {
  json_rpc.make_result(result, id)
}

/// Create a JSON-RPC error response.
pub fn make_json_rpc_error(
  code: Int,
  message: String,
  id: gleam/option.Option(Int),
) -> JsonRpcResponse {
  json_rpc.make_error(code, message, id)
}

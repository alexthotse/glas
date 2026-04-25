//// Glas Desktop – application model, message types, and initial state.
////
//// This module defines the central `Model` record that drives the Lustre
//// Elm-like architecture, along with every `Msg` variant the application
//// can receive.

import lustre/effect

// ================================================================
// Model
// ================================================================

/// The root application state.
pub type Model {
  Model(
    /// The active session identifier returned by the Go backend.
    session_id: Result(String, Nil),
    /// Ordered list of chat messages for the active session.
    messages: List(ChatMessage),
    /// Current unsent text in the input area.
    input: String,
    /// `True` when the core agent is actively streaming a response.
    is_streaming: Bool,
    /// Tools currently being executed (or recently completed).
    active_tools: List(ToolState),
    /// The last error, if any, to display in a toast.
    error: Option(String),
    /// Whether the session sidebar is visible.
    sidebar_open: Bool,
    /// Human-readable name of the currently selected LLM.
    model_name: String,
    /// Active colour theme.
    theme: Theme,
  )
}

// ================================================================
// Theme
// ================================================================

pub type Theme {
  Dark
  Light
}

// ================================================================
// Chat Message
// ================================================================

/// A single chat message (user, assistant, or system).
pub type ChatMessage {
  ChatMessage(
    /// Unique identifier for this message.
    id: String,
    /// Who authored the message.
    role: MessageRole,
    /// Ordered list of content blocks (text, thinking, tool calls, …).
    content: List(MessageContent),
    /// Unix-ish millisecond timestamp.
    timestamp: Int,
  )
}

pub type MessageRole {
  User
  Assistant
  System
}

/// A piece of content inside a chat message. Messages may contain multiple
/// blocks (e.g. a thinking block followed by text and a tool call).
pub type MessageContent {
  Text(String)
  Thinking(String)
  ToolCall(name: String, arguments: String, result: Option(String))
  Error(String)
}

// ================================================================
// Tool State
// ================================================================

/// Tracks the lifecycle of a tool execution.
pub type ToolState {
  ToolState(
    name: String,
    status: ToolRunStatus,
    output: Option(String),
  )
}

pub type ToolRunStatus {
  Pending
  Running
  Completed
  Failed(String)
}

// ================================================================
// Messages
// ================================================================

/// Every possible action the application can react to.
pub type Msg {
  /// The user typed in the input field.
  UpdateInput(String)
  /// The user pressed Enter / clicked Send.
  SubmitPrompt
  /// A JSON-RPC event arrived from the Go backend via the event bus.
  AgentEvent(String)
  /// A new session was successfully created.
  SessionStarted(String)
  /// Something went wrong (session creation, API call, etc.).
  SessionError(String)
  /// Toggle the session sidebar visibility.
  ToggleSidebar
  /// Change the active LLM model.
  SetModel(String)
  /// Switch between dark and light themes.
  ToggleTheme
  /// Cancel the current in-flight generation.
  Abort
  /// Intentional no-op (used as a default/disabled effect result).
  NoOp
  /// Clear the displayed error toast.
  ClearError
  /// Scroll the message list to the bottom (handled in `update` via effect).
  ScrollToBottom
}

// ================================================================
// Init
// ================================================================

/// Build the initial model and a command that starts a new session with
/// the Go backend.
pub fn init() -> #(Model, effect.Effect(Msg)) {
  #(
    Model(
      session_id: Error(Nil),
      messages: [],
      input: "",
      is_streaming: False,
      active_tools: [],
      error: None,
      sidebar_open: True,
      model_name: "gpt-4",
      theme: Dark,
    ),
    start_session("gpt-4"),
  )
}

/// Create an effect that asks the Go backend to start a new session.
pub fn start_session(model_name: String) -> effect.Effect(Msg) {
  do_start_session(model_name)
}

// This will be implemented in the bridge module; we declare it here so
// the model module stays self-contained during init.
fn do_start_session(model_name: String) -> effect.Effect(Msg) {
  effect.none()
}

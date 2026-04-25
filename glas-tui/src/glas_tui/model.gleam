//// TEA Model and Msg types for the Glas TUI.
////
//// This module defines the central application state (`Model`),
//// all possible messages (`Msg`) that can trigger state transitions,
//// and supporting types for displaying messages, tool outputs,
//// connection status, and input mode.

import glas_core/message.{type Message, type Content, type Role}

// ── Status ──────────────────────────────────────────────────────────

/// Represents the current connection status to the Glas core agent.
pub type Status {
  /// Not connected to any core agent process.
  Disconnected
  /// In the process of establishing a session.
  Connecting
  /// Connected and session established; stores the session identifier.
  Connected(session_id: String)
  /// An error occurred during connection or communication.
  Error(String)
}

// ── Input Mode ──────────────────────────────────────────────────────

/// Current input mode, following vim-like modal editing.
pub type InputMode {
  /// Normal mode: navigation and command keys are active.
  Normal
  /// Insert mode: typed characters are appended to the input buffer.
  Insert
}

// ── Core Model ──────────────────────────────────────────────────────

/// The root application model for the Glas TUI.
///
/// Contains all state needed to render the interface and respond to
/// user input and agent events.
pub type Model {
  Model(
    /// Current connection status to the core agent.
    status: Status,
    /// List of conversation messages for display.
    messages: List(DisplayMessage),
    /// Current text in the input buffer.
    input: String,
    /// Cursor position within the input buffer (character index).
    cursor: Int,
    /// Current input mode (Normal or Insert).
    input_mode: InputMode,
    /// Number of lines scrolled up from the bottom of messages.
    scroll_offset: Int,
    /// Terminal viewport height in rows (updated on resize).
    viewport_height: Int,
    /// Optional notification message shown temporarily.
    notification: Option(String),
    /// Active and recently completed tool executions.
    tool_outputs: List(ToolOutput),
  )
}

// ── Display Types ───────────────────────────────────────────────────

/// A single conversation message prepared for rendering in the TUI.
pub type DisplayMessage {
  DisplayMessage(
    /// The role of the message author.
    role: Role,
    /// Content blocks in this message (may be mixed types).
    content: List(DisplayContent),
    /// Whether this message is still being streamed by the agent.
    is_streaming: Bool,
  )
}

/// A block of content within a display message.
/// Each variant maps to a different rendering style.
pub type DisplayContent {
  /// Plain text content from the assistant or user.
  TextBlock(text: String)
  /// Thinking/reasoning content (shown dimmed).
  ThinkingBlock(text: String)
  /// A tool invocation with name, arguments, and optional result.
  ToolCallBlock(
    name: String,
    arguments: String,
    result: Option(String),
  )
  /// An error that occurred during generation.
  ErrorBlock(message: String)
}

// ── Tool Output Tracking ────────────────────────────────────────────

/// Tracks the status of an individual tool execution.
pub type ToolOutput {
  ToolOutput(
    /// The human-readable name of the tool being executed.
    tool_name: String,
    /// The current execution status.
    status: ToolStatus,
    /// Any output text produced by the tool so far.
    output: String,
  )
}

/// Execution status of a tool invocation.
pub type ToolStatus {
  /// Tool is currently running.
  Running
  /// Tool completed successfully.
  Completed
  /// Tool execution failed.
  Failed
}

// ── Messages ────────────────────────────────────────────────────────

/// All possible messages that can update the application state.
/// These are produced by user input, core agent events, timers,
/// and internal state transitions.
pub type Msg {
  /// A key was pressed by the user.
  KeyPress(shore/key.Key)
  /// User submitted the current input prompt.
  SubmitPrompt
  /// A JSON-RPC event was received from the core agent.
  AgentEvent(gleam/json.Json)
  /// A line of text was received on the core agent's stdout.
  CoreStdoutLine(String)
  /// A line of text was received on the core agent's stderr.
  CoreStderrLine(String)
  /// The core agent subprocess has started; contains the Erlang PID.
  CoreStarted(Pid)
  /// The core agent subprocess has exited; contains the exit code.
  CoreExited(Int)
  /// Connection or session status has changed.
  StatusUpdate(Status)
  /// Periodic tick for animations (spinner, blink, etc.).
  Tick
  /// User requested to quit the application.
  Quit
  /// Scroll the message view up by some amount.
  ScrollUp
  /// Scroll the message view down by some amount.
  ScrollDown
  /// Scroll the message view to the very bottom.
  ScrollToBottom
  /// Copy a string to the system clipboard.
  CopyToClipboard(String)
}

// ── Pid type alias ──────────────────────────────────────────────────

/// Erlang process identifier for the core agent subprocess.
/// We alias this here so the Msg type stays self-contained.
pub type Pid {
  Pid(Int, Int, Int, Int)
}

// ── Initialization ──────────────────────────────────────────────────

/// Initialize the application model and return the first set of commands.
///
/// Sets up the initial disconnected state, empty message history,
/// insert mode, and spawns the core agent subprocess.
pub fn init() -> #(Model, List(shore/Cmd(Msg))) {
  let model = Model(
    status: Disconnected,
    messages: [],
    input: "",
    cursor: 0,
    input_mode: Insert,
    scroll_offset: 0,
    viewport_height: 24,
    notification: None,
    tool_outputs: [],
  )
  let cmd = start_core_agent()
  #(model, [cmd])
}

// ── Helpers ─────────────────────────────────────────────────────────

/// Build a `Cmd` that starts the core agent subprocess.
///
/// This function delegates to the `rpc` module which handles the
/// actual process spawning and stdout/stderr listener setup.
pub fn start_core_agent() -> shore/Cmd(Msg) {
  glas_tui/rpc.start_core_agent()
}

/// Create an empty user display message from a text string.
pub fn user_message(text: String) -> DisplayMessage {
  DisplayMessage(
    role: message.User,
    content: [TextBlock(text:)],
    is_streaming: False,
  )
}

/// Create an empty streaming assistant message placeholder.
pub fn assistant_message_start() -> DisplayMessage {
  DisplayMessage(
    role: message.Assistant,
    content: [],
    is_streaming: True,
  )
}

/// Extract the display label for a role, e.g. "You" or "Glas".
pub fn role_label(role: Role) -> String {
  case role {
    message.User -> "You"
    message.Assistant -> "Glas"
    message.System -> "System"
  }
}

/// Determine if there are any currently running tool executions.
pub fn has_running_tools(tool_outputs: List(ToolOutput)) -> Bool {
  tool_outputs
  |> list.any(fn(output) {
    case output.status {
      Running -> True
      Completed -> False
      Failed -> False
    }
  })
}

/// Extract a short session identifier from a full session ID string.
/// Returns the first 8 characters followed by "..." if the ID is longer.
pub fn short_session_id(session_id: String) -> String {
  case string.length(session_id) > 8 {
    True -> string.slice(session_id, 0, 8) <> "..."
    False -> session_id
  }
}

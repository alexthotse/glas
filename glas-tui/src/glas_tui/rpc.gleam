//// RPC communication layer for the Glas TUI.
////
//// This module manages the lifecycle of the core agent subprocess,
//// including spawning, JSON-RPC message encoding/decoding, stdin
//// writing, and stdout/stderr line streaming. All communication with
//// the core agent engine passes through this layer.

import gleam/erlang/process.{type Pid, type Subject}
import gleam/json
import gleam/string
import gleam/dict
import gleam/result
import gleam/list
import glas_core/json_rpc.{
  type JsonRpcRequest,
  type JsonRpcNotification,
  JsonRpcRequest,
  JsonRpcNotification,
  call,
  notification,
  encode_request_line,
}
import glas_tui/model.{type Msg, type Status, CoreStarted, CoreExited, CoreStdoutLine, CoreStderrLine}

// ── Sequential Request ID ───────────────────────────────────────────

/// Module-level mutable counter for JSON-RPC request IDs.
/// Each call increments this to ensure unique IDs across the session.
var rpc_id_counter = 1

/// Allocate and return the next JSON-RPC request ID.
fn allocate_id() -> Int {
  let id = rpc_id_counter
  rpc_id_counter = rpc_id_counter + 1
  id
}

// ── Core Agent Lifecycle ────────────────────────────────────────────

/// Start the Glas core agent as a subprocess.
///
/// This command spawns the core agent binary, connects its stdout
/// and stderr to line-buffered listeners, and reports the process
/// PID back to the TUI via a `CoreStarted` message.
///
/// The core agent is expected to communicate via newline-delimited
/// JSON-RPC messages on stdin/stdout.
pub fn start_core_agent() -> shore/Cmd(Msg) {
  shore/cmd.perform(fn() {
    // Determine the command to execute for the core agent
    let core_command = find_core_agent_binary()

    // Spawn the core agent as an Erlang port (OS process)
    case spawn_port(core_command) {
      Ok(pid) -> {
        // Start background listeners for stdout and stderr
        process.start(fn() { monitor_stdout(pid) })
        process.start(fn() { monitor_stderr(pid) })

        // Report the PID back to the TUI
        CoreStarted(pid)
      }
      Error(reason) -> {
        // If spawning fails, report via stderr handler path
        CoreStderrLine("Failed to start core agent: " <> reason)
      }
    }
  })
}

/// Locate the core agent binary.
///
/// Checks common locations:
/// 1. `../glas-core/_build/default/bin/glas_core`
/// 2. `glas-core` on PATH
/// 3. Falls back to running via `gleam run` in the glas-core directory
fn find_core_agent_binary() -> String {
  // In production, the core agent binary would be at a known path.
  // For development, we try multiple locations.
  let candidate_paths = [
    "../glas-core/_build/default/bin/glas_core",
    "./glas-core/_build/default/bin/glas_core",
    "_build/default/bin/glas_core",
  ]

  let found = list.find(candidate_paths, fn(path) {
    file_exists(path)
  })

  case found {
    Ok(path) -> path
    Error(_) -> "gleam"
  }
}

/// Check if a file exists at the given path.
fn file_exists(path: String) -> Bool {
  case erlang_file_read_file_info(path) {
    Ok(_) -> True
    Error(_) -> False
  }
}

/// Spawn an OS process using Erlang ports.
///
/// The port is opened with line-delimited output mode so that
/// each line from the subprocess is delivered as a separate message.
@external(erlang, "glas_tui_rpc_ffi", "spawn_port")
fn spawn_port(command: String) -> Result(Pid, String)

/// Monitor the stdout of the core agent process.
///
/// Reads lines from the process stdout and delivers each one
/// to the TUI as a `CoreStdoutLine` message.
fn monitor_stdout(pid: Pid) -> Nil {
  case read_port_line(pid) {
    Ok(line) -> {
      // Deliver the line to the TUI's update function
      shore/cmd.send(CoreStdoutLine(line))
      // Continue monitoring
      monitor_stdout(pid)
    }
    Error(:eof) -> {
      // Process exited — report the exit
      let exit_code = get_port_exit_status(pid)
      shore/cmd.send(CoreExited(exit_code))
    }
    Error(reason) -> {
      shore/cmd.send(CoreStderrLine("Stdout read error: " <> string.inspect(reason)))
      let exit_code = get_port_exit_status(pid)
      shore/cmd.send(CoreExited(exit_code))
    }
  }
}

/// Monitor the stderr of the core agent process.
fn monitor_stderr(pid: Pid) -> Nil {
  case read_port_stderr_line(pid) {
    Ok(line) -> {
      shore/cmd.send(CoreStderrLine(line))
      monitor_stderr(pid)
    }
    Error(:eof) -> Nil
    Error(reason) -> {
      shore/cmd.send(CoreStderrLine("Stderr read error: " <> string.inspect(reason)))
      Nil
    }
  }
}

@external(erlang, "glas_tui_rpc_ffi", "read_port_line")
fn read_port_line(pid: Pid) -> Result(String, DynamicError)

@external(erlang, "glas_tui_rpc_ffi", "read_port_stderr_line")
fn read_port_stderr_line(pid: Pid) -> Result(String, DynamicError)

@external(erlang, "glas_tui_rpc_ffi", "get_port_exit_status")
fn get_port_exit_status(pid: Pid) -> Int

// ── JSON-RPC Sending ────────────────────────────────────────────────

/// Send a JSON-RPC request to the core agent process.
///
/// Encodes the request as a newline-delimited JSON string and
/// writes it to the process's stdin.
pub fn send_rpc(method: String, params: json.Json, core_pid: Pid) -> shore/Cmd(Msg) {
  shore/cmd.perform(fn() {
    let id = allocate_id()
    let request = call(method, params, id)
    let encoded = encode_request_line(request)
    write_to_stdin(core_pid, encoded)
    // For notifications (fire-and-forget), there's nothing to wait for.
    // For calls, the response will come back on stdout as a JSON-RPC response.
    Nil
  })
}

/// Send a JSON-RPC notification to the core agent process.
///
/// Unlike `send_rpc`, notifications have no ID and do not expect
/// a response from the server.
pub fn send_notification(
  method: String,
  params: json.Json,
  core_pid: Pid,
) -> shore/Cmd(Msg) {
  shore/cmd.perform(fn() {
    let notif = notification(method, params)
    let encoded = json_rpc.encode_notification_line(notif)
    write_to_stdin(core_pid, encoded)
    Nil
  })
}

// ── High-Level RPC Methods ──────────────────────────────────────────

/// Send a user prompt to the core agent.
///
/// This triggers the agent loop to process the prompt and begin
/// generating a response, which will arrive as a stream of
/// JSON-RPC notifications on stdout.
pub fn send_prompt(prompt: String, pid: Pid) -> shore/Cmd(Msg) {
  let params = json.object([
    #("prompt", json.string(prompt)),
  ])
  send_rpc("agent/prompt", params, pid)
}

/// Send an abort signal to the core agent.
///
/// This interrupts any currently running agent loop, cancelling
/// in-progress tool calls and stopping text generation.
pub fn send_abort(pid: Pid) -> shore/Cmd(Msg) {
  send_rpc("agent/abort", json.null(), pid)
}

/// Start a new session with the core agent.
///
/// Sends session configuration including the model to use and
/// the system prompt. The core agent responds with a session ID.
pub fn send_session_start(pid: Pid) -> shore/Cmd(Msg) {
  let params = json.object([
    #("model", json.string("gpt-4")),
    #("system_prompt", json.string("You are Glas, a helpful AI coding assistant. Help the user with coding tasks, answer questions, and provide clear explanations.")),
  ])
  send_rpc("session/start", params, pid)
}

/// Request the core agent to compact (summarize) the conversation.
///
/// Useful for long conversations where the context window is
/// getting full. The agent creates a summary and replaces the
/// message history with the compacted version.
pub fn send_compact(pid: Pid) -> shore/Cmd(Msg) {
  send_rpc("session/compact", json.null(), pid)
}

/// Change the active AI model.
///
/// Allows switching between different model backends (e.g.
/// gpt-4, gpt-3.5-turbo, claude-3, etc.) during a session.
pub fn send_model_set(model_name: String, pid: Pid) -> shore/Cmd(Msg) {
  let params = json.object([
    #("model", json.string(model_name)),
  ])
  send_rpc("model/set", params, pid)
}

/// Request a list of available models from the core agent.
pub fn send_model_list(pid: Pid) -> shore/Cmd(Msg) {
  send_rpc("model/list", json.null(), pid)
}

/// Send a raw JSON-RPC notification for agent control.
pub fn send_agent_notification(
  method: String,
  params: json.Json,
  pid: Pid,
) -> shore/Cmd(Msg) {
  send_notification(method, params, pid)
}

// ── Stdin Writing ───────────────────────────────────────────────────

/// Write a string to the core agent process's stdin.
///
/// Uses Erlang interop to send data to the port's input stream.
/// The string is converted to a binary for efficient transport.
@external(erlang, "glas_tui_rpc_ffi", "write_to_stdin")
fn write_to_stdin(pid: Pid, data: String) -> Nil

/// Close the core agent process's stdin.
///
/// Signals to the core agent that no more input will be sent,
/// allowing it to finish processing and exit cleanly.
@external(erlang, "glas_tui_rpc_ffi", "close_stdin")
fn close_stdin(pid: Pid) -> Nil

// ── JSON-RPC Notification Encoding ──────────────────────────────────

/// Encode a JSON-RPC notification as a newline-terminated string.
fn encode_notification_line(notif: JsonRpcNotification) -> String {
  let fields = [
    #("jsonrpc", json.string("2.0")),
    #("method", json.string(notif.method)),
    #("params", notif.params),
  ]
  json.object(fields)
  |> json.to_string()
  |> fn(s) { s <> "\n" }
}

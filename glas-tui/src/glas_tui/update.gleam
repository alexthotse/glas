//// TEA update function and message handlers for the Glas TUI.
////
//// This module implements the central `update` function that processes
//// every `Msg` and produces a new `Model` along with any side-effect
//// commands. Each `Msg` variant is dispatched to a dedicated handler
//// function for clarity and maintainability.

import glas_tui/model.{
  type Model,
  type Msg,
  type Status,
  type DisplayMessage,
  type DisplayContent,
  type ToolOutput,
  type ToolStatus,
  type Pid,
  InputMode,
  Model,
  DisplayMessage,
  TextBlock,
  ThinkingBlock,
  ToolCallBlock,
  ErrorBlock,
  ToolOutput,
  Running,
  Completed,
  Failed,
  Disconnected,
  Connecting,
  Connected,
  Error as StatusError,
  user_message,
  assistant_message_start,
  role_label,
  has_running_tools,
}
import glas_core/json_rpc.{
  type JsonRpcRequest,
  type JsonRpcMessage,
  JsonRpcRequest,
  JsonRpcNotification,
  call,
  notification,
  encode_request_line,
  decode,
  get_method,
  get_params,
}
import glas_core/message.{
  type Role,
  type AgentEvent,
  User,
  Assistant,
  AgentStart,
  MessageDelta,
  ThinkingDelta,
  ToolExecutionStart,
  ToolExecutionEnd,
  AgentEnd,
  Error as AgentError,
  parse_agent_event,
}
import gleam/json
import gleam/string
import gleam/list
import gleam/int
import gleam/result
import gleam/option

/// The next JSON-RPC request ID, tracked for sequential numbering.
/// In a real implementation this would be part of the Model state.
var next_rpc_id = 1

/// Allocate and return the next sequential JSON-RPC request ID.
fn next_id() -> Int {
  let id = next_rpc_id
  let assert Ok(_) = int.parse("0")
  next_rpc_id = next_rpc_id + 1
  id
}

// ── Main Update Dispatch ────────────────────────────────────────────

/// Central update function following the TEA pattern.
///
/// Takes the current model and a message, produces the updated model
/// and a list of commands (side effects) to execute.
pub fn update(model: Model, msg: Msg) -> #(Model, List(shore/Cmd(Msg))) {
  case msg {
    KeyPress(key) -> handle_key_press(model, key)
    SubmitPrompt -> handle_submit(model)
    AgentEvent(json_val) -> handle_agent_event(model, json_val)
    CoreStdoutLine(line) -> handle_stdout(model, line)
    CoreStderrLine(line) -> handle_stderr(model, line)
    CoreStarted(pid) -> handle_core_started(model, pid)
    CoreExited(code) -> handle_core_exit(model, code)
    StatusUpdate(status) -> handle_status_update(model, status)
    Tick -> handle_tick(model)
    Quit -> handle_quit(model)
    ScrollUp -> scroll(model, -3)
    ScrollDown -> scroll(model, 3)
    ScrollToBottom -> handle_scroll_to_bottom(model)
    CopyToClipboard(text) -> copy_to_clipboard(model, text)
  }
}

// ── Key Press Handler ───────────────────────────────────────────────

/// Handle keyboard input based on the current input mode.
fn handle_key_press(model: Model, key: shore/key.Key) -> #(Model, List(shore/Cmd(Msg))) {
  case model.input_mode {
    Insert -> handle_insert_key(model, key)
    Normal -> handle_normal_key(model, key)
  }
}

/// Handle keys in Insert mode (character input, editing).
fn handle_insert_key(model: Model, key: shore/key.Key) -> #(Model, List(shore/Cmd(Msg))) {
  case key {
    // Submit the prompt on Enter
    shore/key.Enter ->
      handle_submit(model)

    // Switch to Normal mode on Escape
    shore/key.Escape ->
      case model.input == "" {
        True -> handle_quit(model)
        False -> #(Model(..model, input_mode: Normal, input: "", cursor: 0), [])
      }

    // Quit on Ctrl+C
    shore/key.CtrlC ->
      handle_quit(model)

    // Delete character before cursor on Backspace
    shore/key.Backspace ->
      case model.cursor > 0 {
        True -> {
          let before = string.slice(model.input, 0, model.cursor - 1)
          let after = string.slice(model.input, model.cursor, string.length(model.input))
          #(Model(..model, input: before <> after, cursor: model.cursor - 1), [])
        }
        False -> #(model, [])
      }

    // Clear the entire input line on Ctrl+U
    shore/key.CtrlU ->
      #(Model(..model, input: "", cursor: 0), [])

    // Move cursor left on Left arrow
    shore/key.Left ->
      case model.cursor > 0 {
        True -> #(Model(..model, cursor: model.cursor - 1), [])
        False -> #(model, [])
      }

    // Move cursor right on Right arrow
    shore/key.Right ->
      case model.cursor < string.length(model.input) {
        True -> #(Model(..model, cursor: model.cursor + 1), [])
        False -> #(model, [])
      }

    // Jump to start of input on Home
    shore/key.Home ->
      #(Model(..model, cursor: 0), [])

    // Jump to end of input on End
    shore/key.End ->
      #(Model(..model, cursor: string.length(model.input)), [])

    // Scroll message view on Page Up
    shore/key.PageUp ->
      scroll(model, -model.viewport_height / 2)

    // Scroll message view on Page Down
    shore/key.PageDown ->
      scroll(model, model.viewport_height / 2)

    // Insert a regular character
    shore/key.Char(char) -> {
      let before = string.slice(model.input, 0, model.cursor)
      let after = string.slice(model.input, model.cursor, string.length(model.input))
      let new_input = before <> char <> after
      #(Model(..model, input: new_input, cursor: model.cursor + 1), [])
    }

    // Ignore any other keys
    _ -> #(model, [])
  }
}

/// Handle keys in Normal mode (vim-like navigation and commands).
fn handle_normal_key(model: Model, key: shore/key.Key) -> #(Model, List(shore/Cmd(Msg))) {
  case key {
    // Enter Insert mode on 'i'
    shore/key.Char("i") ->
      #(Model(..model, input_mode: Insert), [])

    // Enter Insert mode at end of line on 'A'
    shore/key.Char("A") ->
      #(
        Model(
          ..model,
          input_mode: Insert,
          cursor: string.length(model.input),
        ),
        [],
      )

    // Quit on 'q'
    shore/key.Char("q") ->
      handle_quit(model)

    // Submit prompt on Enter
    shore/key.Enter ->
      handle_submit(model)

    // Scroll up on 'k' or Ctrl+K
    shore/key.Char("k") -> scroll(model, -3)
    shore/key.CtrlK -> scroll(model, -3)

    // Scroll down on 'j' or Ctrl+J
    shore/key.Char("j") -> scroll(model, 3)
    shore/key.CtrlJ -> scroll(model, 3)

    // Scroll to bottom on 'G'
    shore/key.Char("G") -> handle_scroll_to_bottom(model)

    // Scroll to top
    shore/key.Char("g") ->
      #(Model(..model, scroll_offset: total_message_lines(model.messages)), [])

    // Compact conversation on 'c'
    shore/key.Char("c") -> {
      case model.status {
        Connected(session_id) -> {
          let cmd = glas_tui/rpc.send_compact(model.status)
          #(
            Model(..model, notification: Some("Compacting conversation...")),
            [cmd],
          )
        }
        _ -> #(model, [])
      }
    }

    // Escape is a no-op in Normal mode
    shore/key.Escape ->
      #(model, [])

    // Ctrl+C to quit
    shore/key.CtrlC ->
      handle_quit(model)

    // Abort agent on Ctrl+A (send abort RPC)
    shore/key.CtrlA -> {
      case model.status {
        Connected(_) ->
          #(model, [glas_tui/rpc.send_abort(model.status)])
        _ -> #(model, [])
      }
    }

    // Ignore other keys
    _ -> #(model, [])
  }
}

// ── Submit Handler ──────────────────────────────────────────────────

/// Handle prompt submission: validate input, send to core, update display.
fn handle_submit(model: Model) -> #(Model, List(shore/Cmd(Msg))) {
  let trimmed = string.trim(model.input)
  case trimmed == "" {
    // Ignore empty input
    True -> #(model, [])

    False -> {
      case model.status {
        Connected(_) -> {
          // Add user message to the display
          let user_msg = user_message(trimmed)
          let new_messages = list.append(model.messages, [user_msg])

          // Send the prompt to the core agent via JSON-RPC
          let cmd = glas_tui/rpc.send_prompt(trimmed, model.status)

          // Clear input, scroll to bottom, switch to insert mode
          #(
            Model(
              ..model,
              messages: new_messages,
              input: "",
              cursor: 0,
              scroll_offset: 0,
              input_mode: Insert,
            ),
            [cmd],
          )
        }
        Disconnected ->
          #(
            Model(
              ..model,
              notification: Some("Error: Not connected to core agent"),
            ),
            [],
          )
        Connecting ->
          #(
            Model(
              ..model,
              notification: Some("Error: Still connecting, please wait..."),
            ),
            [],
          )
        StatusError(msg) ->
          #(
            Model(
              ..model,
              notification: Some("Error: " <> msg),
            ),
            [],
          )
      }
    }
  }
}

// ── Agent Event Handler ─────────────────────────────────────────────

/// Handle a JSON-RPC event/notification from the core agent.
///
/// Parses the event and updates the message display accordingly,
/// handling streaming text, thinking blocks, tool calls, and errors.
fn handle_agent_event(model: Model, json_val: json.Json) -> #(Model, List(shore/Cmd(Msg))) {
  // Attempt to parse the JSON as a JSON-RPC message
  case decode_json_value(json_val) {
    Ok(rpc_message) -> {
      case get_method(rpc_message) {
        Ok(method) -> {
          let params = get_params(rpc_message) |> result.unwrap(json.null())
          case parse_agent_event(method, params) {
            Ok(agent_event) -> apply_agent_event(model, agent_event)
            Error(parse_err) ->
              #(
                Model(
                  ..model,
                  notification: Some("Parse error: " <> parse_err),
                ),
                [],
              )
          }
        }
        Error(_) -> {
          // Could be a JSON-RPC response to our request — handle session start response
          handle_rpc_response(model, rpc_message)
        }
      }
    }
    Error(err) ->
      #(
        Model(
          ..model,
          notification: Some("Invalid JSON-RPC: " <> err),
        ),
        [],
      )
  }
}

/// Apply a parsed agent event to the model, updating messages and tool outputs.
fn apply_agent_event(model: Model, event: AgentEvent) -> #(Model, List(shore/Cmd(Msg))) {
  case event {
    // Agent started generating — add a new streaming assistant message
    AgentStart -> {
      let new_msg = assistant_message_start()
      #(Model(..model, messages: list.append(model.messages, [new_msg])), [])
    }

    // Text delta received — append to the last assistant message
    MessageDelta(text) ->
      case model.messages {
        [DisplayMessage(role: Assistant, content, is_streaming: True, ..), ..rest] -> {
          let updated_content = case content {
            [TextBlock(existing), ..remaining] ->
              [TextBlock(text: existing <> text), ..remaining]
            other ->
              [TextBlock(text:), ..other]
          }
          let updated_msg = DisplayMessage(
            role: Assistant,
            content: updated_content,
            is_streaming: True,
          )
          #(Model(..model, messages: [updated_msg, ..rest]), [])
        }
        _ ->
          // No streaming message exists yet — create one
          let new_msg = DisplayMessage(
            role: Assistant,
            content: [TextBlock(text:)],
            is_streaming: True,
          )
          #(Model(..model, messages: list.append(model.messages, [new_msg])), [])
      }

    // Thinking delta received — append a thinking block
    ThinkingDelta(text) ->
      case model.messages {
        [DisplayMessage(role: Assistant, content, is_streaming: True, ..), ..rest] -> {
          let updated_content = case content {
            [ThinkingBlock(existing), ..remaining] ->
              [ThinkingBlock(text: existing <> text), ..remaining]
            other ->
              [ThinkingBlock(text:), ..other]
          }
          let updated_msg = DisplayMessage(
            role: Assistant,
            content: updated_content,
            is_streaming: True,
          )
          #(Model(..model, messages: [updated_msg, ..rest]), [])
        }
        _ ->
          let new_msg = DisplayMessage(
            role: Assistant,
            content: [ThinkingBlock(text:)],
            is_streaming: True,
          )
          #(Model(..model, messages: list.append(model.messages, [new_msg])), [])
      }

    // Tool execution started — add a running tool output entry
    ToolExecutionStart(tool_name, tool_call_id) -> {
      let tool_out = ToolOutput(tool_name:, status: Running, output: "")
      let new_tool_outputs = list.append(model.tool_outputs, [tool_out])

      // Also add a tool call block to the last streaming assistant message
      let updated_messages = case model.messages {
        [DisplayMessage(role: Assistant, content, is_streaming: True, ..), ..rest] -> {
          let tool_block = ToolCallBlock(
            name: tool_name,
            arguments: "",
            result: None,
          )
          let updated_msg = DisplayMessage(
            role: Assistant,
            content: list.append(content, [tool_block]),
            is_streaming: True,
          )
          [updated_msg, ..rest]
        }
        other -> other
      }

      #(
        Model(
          ..model,
          tool_outputs: new_tool_outputs,
          messages: updated_messages,
        ),
        [],
      )
    }

    // Tool execution completed — update the tool output to Completed
    ToolExecutionEnd(tool_call_id, result_text) -> {
      let updated_tool_outputs = model.tool_outputs
        |> list.map(fn(output) {
          case output.status {
            Running -> ToolOutput(
              tool_name: output.tool_name,
              status: Completed,
              output: result_text,
            )
            Completed -> output
            Failed -> output
          }
        })

      // Also update the tool call block in the last assistant message
      let updated_messages = model.messages
        |> list.map(fn(msg) {
          case msg {
            DisplayMessage(role: Assistant, content, is_streaming) -> {
              let updated_content = content
                |> list.map(fn(block) {
                  case block {
                    ToolCallBlock(name, arguments, None) ->
                      ToolCallBlock(name:, arguments:, result: Some(result_text))
                    other -> other
                  }
                })
              DisplayMessage(
                role: Assistant,
                content: updated_content,
                is_streaming:,
              )
            }
            other -> other
          }
        })

      #(
        Model(
          ..model,
          tool_outputs: updated_tool_outputs,
          messages: updated_messages,
        ),
        [],
      )
    }

    // Agent finished generating — mark the last message as complete
    AgentEnd ->
      case model.messages {
        [DisplayMessage(role: Assistant, content, ..), ..rest] -> {
          let updated_msg = DisplayMessage(
            role: Assistant,
            content:,
            is_streaming: False,
          )
          #(Model(..model, messages: list.append([updated_msg], rest)), [])
        }
        _ -> #(model, [])
      }

    // Error occurred — add an error block to the display
    AgentError(error_msg) -> {
      let error_block = ErrorBlock(message: error_msg)
      case model.messages {
        [DisplayMessage(role: Assistant, content, is_streaming: True, ..), ..rest] -> {
          let updated_content = list.append(content, [error_block])
          let updated_msg = DisplayMessage(
            role: Assistant,
            content: updated_content,
            is_streaming: False,
          )
          #(Model(..model, messages: [updated_msg, ..rest]), [])
        }
        _ -> {
          let error_msg = DisplayMessage(
            role: Assistant,
            content: [error_block],
            is_streaming: False,
          )
          #(Model(..model, messages: list.append(model.messages, [error_msg])), [])
        }
      }
    }
  }
}

// ── Core Process Handlers ───────────────────────────────────────────

/// Handle the core agent subprocess starting.
fn handle_core_started(model: Model, pid: Pid) -> #(Model, List(shore/Cmd(Msg))) {
  let new_model = Model(..model, status: Connecting)
  // Send a session/start JSON-RPC request to the newly started core
  let cmd = glas_tui/rpc.send_session_start(model.status)
  #(new_model, [cmd])
}

/// Handle the core agent subprocess exiting.
fn handle_core_exit(model: Model, exit_code: Int) -> #(Model, List(shore/Cmd(Msg))) {
  let notification = case exit_code {
    0 -> Some("Core agent exited normally")
    _ -> Some("Core agent exited with code " <> int.to_string(exit_code))
  }
  #(
    Model(
      ..model,
      status: Disconnected,
      notification:,
    ),
    [],
  )
}

// ── Stdout / Stderr Handlers ───────────────────────────────────────

/// Handle a line from the core agent's stdout.
/// Tries to parse it as JSON-RPC and forward as an AgentEvent.
fn handle_stdout(model: Model, line: String) -> #(Model, List(shore/Cmd(Msg))) {
  let trimmed = string.trim(line)
  case trimmed == "" {
    True -> #(model, [])
    False -> {
      case json.decode_string(trimmed) {
        Ok(json_val) -> handle_agent_event(model, json_val)
        Error(_) ->
          // Non-JSON output — treat as plain text from the agent
          case model.messages {
            [DisplayMessage(role: Assistant, content, is_streaming: True, ..), ..rest] -> {
              let updated_content = case content {
                [TextBlock(existing), ..remaining] ->
                  [TextBlock(text: existing <> "\n" <> trimmed), ..remaining]
                other ->
                  [TextBlock(text: trimmed), ..other]
              }
              let updated_msg = DisplayMessage(
                role: Assistant,
                content: updated_content,
                is_streaming: True,
              )
              #(Model(..model, messages: [updated_msg, ..rest]), [])
            }
            _ -> #(model, [])
          }
      }
    }
  }
}

/// Handle a line from the core agent's stderr.
/// Typically logged to the notification area.
fn handle_stderr(model: Model, line: String) -> #(Model, List(shore/Cmd(Msg))) {
  let trimmed = string.trim(line)
  case trimmed == "" {
    True -> #(model, [])
    False ->
      #(
        Model(
          ..model,
          notification: Some("Core stderr: " <> trimmed),
        ),
        [],
      )
  }
}

// ── Status Update Handler ───────────────────────────────────────────

/// Handle a connection status update.
fn handle_status_update(model: Model, status: Status) -> #(Model, List(shore/Cmd(Msg))) {
  let notification = case status {
    Connected(session_id) -> Some("Connected to session " <> session_id)
    Connecting -> Some("Connecting to core agent...")
    Disconnected -> Some("Disconnected from core agent")
    StatusError(msg) -> Some("Connection error: " <> msg)
  }
  #(Model(..model, status:, notification:), [])
}

// ── Tick Handler ────────────────────────────────────────────────────

/// Handle periodic tick events.
/// Used for animations (blinking cursor, spinner rotation).
/// Currently a no-op but reserved for future use.
fn handle_tick(model: Model) -> #(Model, List(shore/Cmd(Msg))) {
  // The tick event can be used for:
  // - Rotating spinner characters for running tools
  // - Blinking cursor in the input bar
  // - Auto-scrolling during streaming
  // For now we pass through unchanged.
  #(
    model,
    case has_running_tools(model.tool_outputs) {
      True -> [shore/tick(shore/duration/milliseconds(100))]
      False -> []
    },
  )
}

// ── Quit Handler ────────────────────────────────────────────────────

/// Handle application quit request.
fn handle_quit(model: Model) -> #(Model, List(shore/Cmd(Msg))) {
  // If connected, try to gracefully close the session first
  let cmds = case model.status {
    Connected(_) -> [glas_tui/rpc.send_abort(model.status)]
    _ -> []
  }
  #(model, list.append(cmds, [shore/exit()]))
}

// ── Scroll Handlers ─────────────────────────────────────────────────

/// Scroll the message view by a relative number of lines.
fn scroll(model: Model, delta: Int) -> #(Model, List(shore/Cmd(Msg))) {
  let total = total_message_lines(model.messages)
  let max_offset = case total > model.viewport_height {
    True -> total - model.viewport_height
    False -> 0
  }
  let new_offset = int.max(0, int.min(model.scroll_offset + delta, max_offset))
  #(Model(..model, scroll_offset: new_offset), [])
}

/// Scroll the message view to the very bottom (latest messages visible).
fn handle_scroll_to_bottom(model: Model) -> #(Model, List(shore/Cmd(Msg))) {
  #(Model(..model, scroll_offset: 0), [])
}

// ── Clipboard Handler ───────────────────────────────────────────────

/// Copy a string to the system clipboard.
fn copy_to_clipboard(model: Model, text: String) -> #(Model, List(shore/Cmd(Msg))) {
  let cmd = shore/clipboard_copy(text)
  #(
    Model(..model, notification: Some("Copied to clipboard")),
    [cmd],
  )
}

// ── JSON-RPC Response Handler ───────────────────────────────────────

/// Handle a JSON-RPC response to a request we sent.
fn handle_rpc_response(model: Model, response: JsonRpcMessage) -> #(Model, List(shore/Cmd(Msg))) {
  case response {
    // Handle successful session/start response
    json_rpc.Response(JsonRpcResponse(id: _, result: Some(json.Object(fields)), error: None)) -> {
      let session_id = fields
        |> dict.get("session_id")
        |> result.map(fn(v) {
          case v {
            json.String(s) -> s
            _ -> "unknown"
          }
        })
        |> result.unwrap("unknown")
      #(
        Model(
          ..model,
          status: Connected(session_id),
          notification: Some("Session started: " <> session_id),
        ),
        [],
      )
    }
    // Handle error response
    json_rpc.Response(JsonRpcResponse(error: Some(error), ..)) -> {
      #(
        Model(
          ..model,
          notification: Some("RPC error: " <> error.message),
        ),
        [],
      )
    }
    _ -> #(model, [])
  }
}

// ── JSON Decoding Helper ────────────────────────────────────────────

/// Decode a JSON value as a JSON-RPC message.
fn decode_json_value(json_val: json.Json) -> Result(JsonRpcMessage, String) {
  case json_val {
    json.Object(fields) -> {
      let has_id = dict.has_key(fields, "id")
      let has_method = dict.has_key(fields, "method")

      case has_method {
        True -> {
          let method_result = dict.get(fields, "method")
          case method_result {
            Ok(json.String(method)) -> {
              let params = dict.get(fields, "params")
                |> result.unwrap(json.null())
              case has_id {
                True -> {
                  let id = dict.get(fields, "id")
                    |> result.map(fn(v) {
                      case v {
                        json.Int(n) -> Ok(n)
                        json.String(s) -> int.parse(s)
                        _ -> Error(0)
                      }
                    })
                    |> result.flatten
                    |> result.unwrap(0)
                  Ok(json_rpc.Request(JsonRpcRequest(method:, params:, id: Some(id))))
                }
                False ->
                  Ok(json_rpc.Notification(JsonRpcNotification(method:, params:)))
              }
            }
            _ -> Error("Method must be a string")
          }
        }
        False -> {
          case has_id {
            True -> {
              let id = dict.get(fields, "id")
                |> result.map(fn(v) {
                  case v {
                    json.Int(n) -> Ok(n)
                    json.String(s) -> int.parse(s)
                    _ -> Error(0)
                  }
                })
                |> result.flatten
                |> result.unwrap(0)
              let result_val = dict.get(fields, "result")
                |> result.map_error(fn(_) { "no result" })
                |> option.from_result
              let error_val = dict.get(fields, "error")
                |> result.map(decode_json_rpc_error)
                |> result.map_error(fn(_) { "no error" })
                |> option.from_result
              Ok(json_rpc.Response(json_rpc.JsonRpcResponse(id:, result: result_val, error: error_val)))
            }
            False -> Error("JSON-RPC message must have 'id' or 'method'")
          }
        }
      }
    }
    _ -> Error("JSON-RPC message must be an object")
  }
}

/// Decode a JSON value as a JSON-RPC error.
fn decode_json_rpc_error(json_val: json.Json) -> json_rpc/JsonRpcError {
  case json_val {
    json.Object(fields) -> {
      let code = fields
        |> dict.get("code")
        |> result.map(fn(v) {
          case v {
            json.Int(n) -> n
            _ -> -32603
          }
        })
        |> result.unwrap(-32603)
      let message = fields
        |> dict.get("message")
        |> result.map(fn(v) {
          case v {
            json.String(s) -> s
            _ -> "Unknown error"
          }
        })
        |> result.unwrap("Unknown error")
      json_rpc/JsonRpcError(code:, message:, data: None)
    }
    _ -> json_rpc/JsonRpcError(code: -32603, message: "Invalid error format", data: None)
  }
}

// ── Line Counting ───────────────────────────────────────────────────

/// Calculate the total number of display lines needed for all messages.
/// Used to determine scroll bounds.
fn total_message_lines(messages: List(DisplayMessage)) -> Int {
  messages
  |> list.map(message_line_count)
  |> list.fold(0, int.add)
}

/// Calculate the number of display lines for a single message.
/// Accounts for text wrapping at 80 characters and block separators.
fn message_line_count(msg: DisplayMessage) -> Int {
  let content_lines = msg.content
    |> list.map(content_block_lines)
    |> list.fold(0, int.add)

  // Add 2 for the role label line and a blank separator
  content_lines + 2
}

/// Calculate display lines for a single content block.
fn content_block_lines(block: DisplayContent) -> Int {
  case block {
    TextBlock(text) -> wrap_line_count(text)
    ThinkingBlock(text) -> wrap_line_count(text)
    ToolCallBlock(name, arguments, result) -> {
      let base = 2 // "┌─ <name>" and "└─ done"
      let args_lines = case arguments != "" {
        True -> wrap_line_count(arguments) + 1
        False -> 0
      }
      let result_lines = case result {
        Some(r) -> wrap_line_count(r) + 1
        None -> 0
      }
      base + args_lines + result_lines
    }
    ErrorBlock(message) -> wrap_line_count(message) + 1
  }
}

/// Calculate how many lines a string wraps to at 80-column width.
fn wrap_line_count(text: String) -> Int {
  case string.length(text) {
    0 -> 0
    len -> {
      let base = len / 80
      let remainder = len % 80
      case remainder {
        0 -> base
        _ -> base + 1
      }
    }
  }
}

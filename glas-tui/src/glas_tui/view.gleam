//// View function and rendering primitives for the Glas TUI.
////
//// This module implements the `view` function that transforms the
//// current `Model` into a tree of Shore UI nodes. Each section of
//// the interface (header, messages, tools, input, status bar) is
//// rendered by a dedicated function using Shore layout and style
//// primitives for professional terminal styling.

import shore
import shore/layout
import shore/ui
import shore/style
import shore/key
import glas_tui/model.{
  type Model,
  type DisplayMessage,
  type DisplayContent,
  type ToolOutput,
  type ToolStatus,
  type Status,
  type InputMode,
  InputMode,
  Normal,
  Insert,
  Disconnected,
  Connecting,
  Connected,
  Error as StatusError,
  DisplayMessage,
  TextBlock,
  ThinkingBlock,
  ToolCallBlock,
  ErrorBlock,
  ToolOutput as ToolOut,
  Running,
  Completed,
  Failed,
  role_label,
  has_running_tools,
  short_session_id,
}
import glas_core/message.{type Role, User, Assistant, System}
import gleam/string
import gleam/list

// ── Constants ───────────────────────────────────────────────────────

/// Maximum width for text wrapping in the message display area.
const message_width: Int = 76

/// Spinner characters used for running tool animations.
const spinner_chars: String = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"

// ── Main View ───────────────────────────────────────────────────────

/// Render the entire TUI interface from the current model.
///
/// The layout is a vertical column with five sections:
/// 1. Header bar (1 row)
/// 2. Messages area (flexible, fills available space)
/// 3. Tool outputs bar (1 row when active, hidden otherwise)
/// 4. Input bar (1 row)
/// 5. Status bar (1 row)
pub fn view(model: Model) -> shore/Node(Model.Msg) {
  let children = [
    render_header(model),
    render_messages(model),
    render_tool_outputs(model),
    render_input_bar(model),
    render_status_bar(model),
  ]

  ui.column(children, [style.bg(style/black)])
}

// ── Header ──────────────────────────────────────────────────────────

/// Render the top header bar showing the application title,
/// session identifier, and connection status indicator.
fn render_header(model: Model) -> shore/Node(Model.Msg) {
  let title = " ◆ Glas "

  let session_info = case model.status {
    Connected(session_id) ->
      " │ Session: " <> short_session_id(session_id)
    Connecting -> " │ Connecting..."
    Disconnected -> " │ Disconnected"
    StatusError(msg) -> " │ Error: " <> msg
  }

  let status_indicator = case model.status {
    Connected(_) -> " ● "
    Connecting -> " ◌ "
    Disconnected -> " ○ "
    StatusError(_) -> " ✕ "
  }

  let status_color = case model.status {
    Connected(_) -> [style.fg(style/green)]
    Connecting -> [style.fg(style/yellow)]
    Disconnected -> [style.fg(style/gray)]
    StatusError(_) -> [style.fg(style/red)]
  }

  let notification_text = case model.notification {
    Some(note) -> note
    None -> ""
  }

  let notification_node = case model.notification {
    Some(note) ->
      ui.row(
        [
          ui.text(" " <> note <> " ", [
            style.fg(style/black),
            style.bg(style/cyan),
          ]),
        ],
        [layout.fill_width()],
      )
    None -> ui.row([], [])
  }

  ui.column(
    [
      ui.row(
        [
          ui.text(status_indicator, status_color),
          ui.text(title, [style.bold, style.fg(style/magenta)]),
          ui.text(session_info, [style.fg(style/gray)]),
          ui.text("", [], [layout.fill_width()]),
          ui.text("v0.1.0", [style.fg(style/dark_gray)]),
        ],
        [style.bg(style/very_dark_gray)],
      ),
      notification_node,
    ],
    [],
  )
}

// ── Messages ────────────────────────────────────────────────────────

/// Render the scrollable message list area.
///
/// Messages are displayed with role labels, styled differently per role,
/// and content blocks are rendered with appropriate formatting.
/// When messages exceed the viewport, scrolling is supported.
fn render_messages(model: Model) -> shore/Node(Model.Msg) {
  case model.messages {
    [] ->
      // Show a welcome message when no messages exist
      ui.column(
        [
          ui.row([], [], [layout.grow(1)]),
          ui.text("", []),
          ui.text("  Welcome to Glas", [style.bold, style.fg(style/cyan)]),
          ui.text("", []),
          ui.text(
            "  Type your message and press Enter to send.",
            [style.fg(style/gray)],
          ),
          ui.text(
            "  Press i to enter Insert mode, q to quit.",
            [style.fg(style/gray)],
          ),
          ui.text("", []),
          ui.text("  Keybindings:", [style.fg(style/dark_gray)]),
          ui.text("    Enter    Send message", [style.fg(style/dark_gray)]),
          ui.text("    Esc      Cancel / Quit (empty input)", [style.fg(style/dark_gray)]),
          ui.text("    Ctrl+C   Quit", [style.fg(style/dark_gray)]),
          ui.text("    Ctrl+U   Clear input", [style.fg(style/dark_gray)]),
          ui.text("    ↑/↓      Scroll messages", [style.fg(style/dark_gray)]),
          ui.text("    PgUp/Dn  Scroll page", [style.fg(style/dark_gray)]),
          ui.row([], [], [layout.grow(1)]),
        ],
        [layout.fill()],
      )

    messages ->
      let visible_count = model.viewport_height - 4 // Reserve for header, tool, input, status
      let rendered = messages
        |> list.reverse()
        |> list.take(visible_count)
        |> list.reverse()
        |> list.map(render_message)
        |> list.flatten()

      ui.column(rendered, [layout.fill()])
  }
}

/// Render a single display message with its role label and content blocks.
fn render_message(msg: DisplayMessage) -> List(shore/Node(Model.Msg)) {
  let role_label_str = role_label(msg.role)
  let role_styles = role_message_styles(msg.role)

  // Role label line
  let label_line = ui.row(
    [
      ui.text("┌ ", [style.fg(style/dark_gray)]),
      ui.text(role_label_str <> ":", role_styles),
      case msg.is_streaming {
        True -> ui.text(" ✦", [style.fg(style/cyan), style.blink()])
        False -> ui.text("", [])
      },
      ui.text("", [], [layout.fill_width()]),
    ],
    [],
  )

  // Content blocks
  let content_lines = msg.content
    |> list.map(render_content_block)
    |> list.flatten()

  // Bottom border of message
  let bottom_line = ui.row(
    [ui.text("└" <> string.repeat("─", 60), [style.fg(style/dark_gray)])],
    [],
  )

  [label_line, ..content_lines, bottom_line, ui.text("", [])]
}

/// Render a single content block within a message.
fn render_content_block(block: DisplayContent) -> List(shore/Node(Model.Msg)) {
  case block {
    TextBlock(text) ->
      text
      |> wrap_text(message_width)
      |> list.map(fn(line) {
        ui.text("│ " <> line, [style.fg(style/white)])
      })

    ThinkingBlock(text) ->
      [ui.text("│ ⚙ Thinking...", [style.fg(style/dark_gray), style.dim())]]
      |> list.append(
        text
        |> wrap_text(message_width - 2)
        |> list.map(fn(line) {
          ui.text("│   " <> line, [style.fg(style/dark_gray), style.dim()])
        }),
      )

    ToolCallBlock(name, arguments, result) ->
      render_tool_call_block(name, arguments, result)

    ErrorBlock(message) ->
      [
        ui.text("│ ✕ Error:", [style.fg(style/red), style.bold()]),
        ui.text(
          "│   " <> message,
          [style.fg(style/red)],
        ),
      ]
  }
}

/// Render a tool call block with tree-style borders.
fn render_tool_call_block(
  name: String,
  arguments: String,
  result: Option(String),
) -> List(shore/Node(Model.Msg)) {
  let name_line = ui.row(
    [
      ui.text("│ ├─ ", [style.fg(style/dark_gray)]),
      ui.text("🔧 " <> name, [style.fg(style/yellow), style.bold()]),
    ],
    [],
  )

  let args_lines = case arguments != "" && arguments != "{}" {
    True ->
      arguments
      |> wrap_text(message_width - 6)
      |> list.map(fn(line) {
        ui.text("│ │   " <> line, [style.fg(style/dark_gray)])
      })
    False -> []
  }

  let result_lines = case result {
    Some(r) ->
      [
        ui.text("│ └─ Result:", [style.fg(style/green), style.dim()]),
        ..r
          |> wrap_text(message_width - 6)
          |> list.map(fn(line) {
            ui.text("│     " <> line, [style.fg(style/dark_gray)])
          })
      ]
    None ->
      [ui.text("│ └─ Running...", [style.fg(style/yellow), style.blink()])]
  }

  [name_line, ..args_lines, ..result_lines]
}

// ── Tool Outputs Bar ────────────────────────────────────────────────

/// Render a horizontal bar showing active tool executions.
/// Displays tool names with spinning indicators for running tools
/// and completion checkmarks for finished ones.
fn render_tool_outputs(model: Model) -> shore/Node(Model.Msg) {
  case model.tool_outputs {
    [] ->
      ui.text("", [])

    tool_outputs ->
      let tool_nodes = tool_outputs
        |> list.map(render_tool_output_item)
        |> list.intersperse(ui.text("  ", [style.fg(style/dark_gray)]))

      ui.row(
        [
          ui.text(" Tools: ", [style.fg(style/dark_gray), style.dim()]),
          ..tool_nodes
        ],
        [style.bg(style/very_dark_gray)],
      )
  }
}

/// Render a single tool output item with its status indicator.
fn render_tool_output_item(output: ToolOutput) -> shore/Node(Model.Msg) {
  let status_indicator = case output.status {
    Running -> ui.text("⟳ ", [style.fg(style/yellow), style.blink()])
    Completed -> ui.text("✓ ", [style.fg(style/green)])
    Failed -> ui.text("✗ ", [style.fg(style/red)])
  }
  let tool_name_style = case output.status {
    Running -> [style.fg(style/yellow)]
    Completed -> [style.fg(style/green)]
    Failed -> [style.fg(style/red)]
  }
  ui.row(
    [status_indicator, ui.text(output.tool_name, tool_name_style)],
    [],
  )
}

// ── Input Bar ───────────────────────────────────────────────────────

/// Render the text input bar at the bottom of the message area.
///
/// Shows the current input mode indicator ([Insert] or [Normal]),
/// a prompt character, the input text with cursor, and basic hints.
fn render_input_bar(model: Model) -> shore/Node(Model.Msg) {
  // Mode indicator
  let mode_indicator = case model.input_mode {
    Insert ->
      ui.text(" INSERT ", [style.fg(style/black), style.bg(style/green)])
    Normal ->
      ui.text(" NORMAL ", [style.fg(style/black), style.bg(style/cyan)])
  }

  // Prompt character
  let prompt = case model.status {
    Connected(_) -> ui.text("❯ ", [style.fg(style/magenta)])
    _ -> ui.text("❯ ", [style.fg(style/dark_gray)])
  }

  // Input text with cursor
  let input_display = render_input_with_cursor(model.input, model.cursor)

  // Placeholder when input is empty
  let input_node = case model.input == "" {
    True ->
      ui.text("Type a message... (Enter to send, Esc to cancel)", [
        style.fg(style/dark_gray),
        style.dim(),
      ])
    False -> input_display
  }

  ui.row(
    [mode_indicator, ui.text(" "), prompt, input_node],
    [style.bg(style/black)],
  )
}

/// Render the input text string with a visible cursor at the given position.
fn render_input_with_cursor(input: String, cursor_pos: Int) -> shore/Node(Model.Msg) {
  let before = string.slice(input, 0, cursor_pos)
  let cursor_char = case cursor_pos < string.length(input) {
    True -> string.slice(input, cursor_pos, cursor_pos + 1)
    False -> " "
  }
  let after = case cursor_pos < string.length(input) {
    True -> string.slice(input, cursor_pos + 1, string.length(input))
    False -> ""
  }
  let after_text = case after == "" {
    True -> ""
    False -> after
  }

  ui.row(
    [
      ui.text(before, []),
      ui.text(cursor_char, [style.fg(style/black), style.bg(style/white), style.blink()]),
      case after_text == "" {
        True -> ui.text("", [])
        False -> ui.text(after_text, [])
      },
    ],
    [],
  )
}

// ── Status Bar ──────────────────────────────────────────────────────

/// Render the bottom status bar with connection info, message count,
/// and keyboard shortcut hints.
fn render_status_bar(model: Model) -> shore/Node(Model.Msg) {
  // Left side: connection status
  let status_text = case model.status {
    Connected(session_id) ->
      "● Connected"
    Connecting -> "◌ Connecting"
    Disconnected -> "○ Disconnected"
    StatusError(_) -> "✕ Error"
  }
  let status_styles = case model.status {
    Connected(_) -> [style.fg(style/green)]
    Connecting -> [style.fg(style/yellow)]
    Disconnected -> [style.fg(style/gray)]
    StatusError(_) -> [style.fg(style/red)]
  }

  // Center: message count
  let msg_count = list.length(model.messages)
  let msg_text = int.to_string(msg_count) <> " messages"
  let msg_node = ui.text(msg_text, [style.fg(style/gray)])

  // Right side: keybinding hints
  let hints = " Enter:Send  Esc:Cancel  Ctrl+C:Quit  ↑↓:Scroll "
  let hints_node = ui.text(hints, [style.fg(style/dark_gray)])

  ui.row(
    [
      ui.text(" " <> status_text, status_styles),
      ui.text("", [], [layout.fill_width()]),
      msg_node,
      ui.text("  │", [style.fg(style/dark_gray)]),
      hints_node,
    ],
    [style.bg(style/very_dark_gray), style.fg(style/white)],
  )
}

// ── Text Wrapping ───────────────────────────────────────────────────

/// Wrap a string to fit within the given column width.
/// Returns a list of lines, each no longer than `width` characters.
/// Preserves word boundaries when possible.
fn wrap_text(text: String, width: Int) -> List(String) {
  case text == "" {
    True -> [""]
    False -> do_wrap(text, width, "", [])
  }
}

/// Recursive helper for word-aware text wrapping.
fn do_wrap(remaining: String, width: Int, current_line: String, acc: List(String)) -> List(String) {
  case remaining {
    "" ->
      case current_line == "" {
        True -> list.reverse(acc)
        False -> list.reverse([current_line, ..acc])
      }

    _ ->
      // Find the next word boundary or wrap point
      case string.length(current_line) >= width {
        True ->
          // Current line is full, emit it and start a new one
          do_wrap(remaining, width, "", [current_line, ..acc])

        False ->
          // Try to add characters up to the width
          let available = width - string.length(current_line)
          case string.length(remaining) <= available {
            True ->
              // Rest fits on current line
              let full_line = current_line <> remaining
              list.reverse([full_line, ..acc])
            False ->
              // Take what fits and look for a word break
              let chunk = string.slice(remaining, 0, available)
              case string.contains(remaining, " ") {
                True ->
                  // Try to break at the last space within the available width
                  let last_space = string.last_index_of(chunk, " ")
                  case last_space {
                    Some(pos) ->
                      case pos == 0 {
                        True ->
                          // Space at start, skip it
                          do_wrap(
                            string.drop_left(remaining, 1),
                            width,
                            current_line,
                            acc,
                          )
                        False -> {
                          let take = string.slice(chunk, 0, pos)
                          let full_line = current_line <> take
                          let rest = string.drop_left(remaining, pos + 1)
                          do_wrap(rest, width, "", [full_line, ..acc])
                        }
                      }
                    None -> {
                      // No space in chunk — hard wrap
                      let full_line = current_line <> chunk
                      let rest = string.drop_left(remaining, available)
                      do_wrap(rest, width, "", [full_line, ..acc])
                    }
                  }
                False ->
                  // No spaces at all — hard wrap
                  let full_line = current_line <> chunk
                  let rest = string.drop_left(remaining, available)
                  do_wrap(rest, width, "", [full_line, ..acc])
              }
          }
      }
  }
}

// ── Style Helpers ───────────────────────────────────────────────────

/// Return the appropriate style list for a message role label.
fn role_message_styles(role: Role) -> List(style/Style) {
  case role {
    User -> [style.fg(style/green), style.bold()]
    Assistant -> [style.fg(style/cyan), style.bold()]
    System -> [style.fg(style/magenta), style.bold()]
  }
}

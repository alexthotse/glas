//// Glas Desktop – view function.
////
//// Renders the full application UI using Lustre's virtual-DOM API.
//// The layout consists of a collapsible sidebar, a scrollable message
//// area, a tool status bar, and a fixed input area at the bottom.

import lustre/element.{type Element}
import lustre/element/html.{div, p, span, button, ul, li, textarea, select, option, h1, h2, h3, code, pre, header, nav, main as main_, section, article, br}
import lustre/element/svg
import lustre/attribute.{attribute, class, id, style, type_, placeholder, disabled, selected, value, href, aria_label, role, tabindex, data, on, on_input, on_keydown, on_click, on_change}
import lustre/event

import glas_desktop/model.{
  type Model, type Msg, type ChatMessage, type MessageContent,
  type ToolState, type ToolRunStatus, type Theme, type MessageRole,
  MessageRole, ToolState, ChatMessage, Theme,
}

// ================================================================
// Public view
// ================================================================

/// Root view: two-column layout with sidebar and main chat area.
pub fn view(model: Model) -> Element(Msg) {
  div(
    [class("glas-root")],
    [
      sidebar(model),
      main_panel(model),
      maybe_error_toast(model.error),
    ],
  )
}

// ================================================================
// Sidebar
// ================================================================

fn sidebar(model: Model) -> Element(Msg) {
  let collapsed_class = case model.sidebar_open {
    True -> ""
    False -> "collapsed"
  }

  div(
    [class("sidebar"), class(collapsed_class)],
    [
      // ── Header ────────────────────────────────────────────────
      div(
        [class("sidebar-header")],
        [
          div([class("sidebar-logo")], [span([], [text("O")])]),
          span([class("sidebar-title")], [text("Glas Desktop")]),
        ],
      ),
      // ── New session button ────────────────────────────────────
      div([class("sidebar-section")], [
        button(
          [class("sidebar-btn"), on_click(fn(_) { model.SetModel(model.model_name) })],
          [text("+ New Session")],
        ),
      ]),
      // ── Sessions ──────────────────────────────────────────────
      div([class("sidebar-section")], [
        p([class("sidebar-section-title")], [text("Sessions")]),
        ul([class("session-list")], []),
      ]),
      // ── Model selector ────────────────────────────────────────
      div([class("sidebar-section")], [
        p([class("sidebar-section-title")], [text("Model")]),
        model_selector(model),
      ]),
      // ── Footer ────────────────────────────────────────────────
      div([class("sidebar-footer")], [
        sidebar_icon_button("Sun", "Light mode", model.ToggleTheme),
        sidebar_icon_button("Compact", "Compact session", model.NoOp),
      ]),
    ],
  )
}

fn model_selector(model: Model) -> Element(Msg) {
  let models = ["gpt-4", "gpt-4o", "gpt-4-turbo", "claude-3-opus", "claude-3-sonnet"]

  let options =
    models
    |> list.map(fn(m) {
      let is_selected = m == model.model_name
      option([value(m), attribute("selected", bool_to_string(is_selected))], [
        text(m),
      ])
    })

  select(
    [class("model-select"), on_change(fn(ev) {
      let value = event.value(ev)
      model.SetModel(value)
    })],
    options,
  )
}

fn sidebar_icon_button(label: String, aria: String, msg: Msg) -> Element(Msg) {
  button(
    [class("sidebar-btn"), aria_label(aria), on_click(fn(_) { msg })],
    [span([], [text(label)])],
  )
}

// ================================================================
// Main Panel
// ================================================================

fn main_panel(model: Model) -> Element(Msg) {
  div(
    [class("main")],
    [
      main_header(model),
      message_area(model),
      tool_bar(model.active_tools),
      input_area(model),
    ],
  )
}

fn main_header(model: Model) -> Element(Msg) {
  let status_text = case model.session_id {
    Ok(_) -> "Connected"
    Error(_) -> "Connecting…"
  }

  let status_dot_class = case model.is_streaming {
    True -> "status-dot streaming"
    False -> case model.session_id {
      Ok(_) -> "status-dot"
      Error(_) -> "status-dot disconnected"
    }
  }

  header(
    [class("main-header")],
    [
      button(
        [class("toggle-sidebar-btn"), on_click(fn(_) { model.ToggleSidebar })],
        [svg_icon("menu")],
      ),
      span([class("main-header-title")], [text("Chat")]),
      div(
        [class("main-header-status")],
        [span([class(status_dot_class)], []), text(status_text)],
      ),
    ],
  )
}

// ================================================================
// Message Area
// ================================================================

fn message_area(model: Model) -> Element(Msg) {
  div(
    [class("messages"), attribute("data-messages", "true")],
    [
      case model.messages {
        [] -> empty_state(model)
        _ -> message_list(model)
      },
    ],
  )
}

fn empty_state(model: Model) -> Element(Msg) {
  div(
    [class("messages-inner")],
    [
      div(
        [class("empty-state")],
        [
          span([class("empty-state-icon")], [text("◆")]),
          h2([class("empty-state-title")], [text("Glas is ready")]),
          p(
            [class("empty-state-text")],
            [
              text("Start a conversation with the AI coding agent. "),
              text("Ask questions, request code, or describe a task."),
            ],
          ),
        ],
      ),
    ],
  )
}

fn message_list(model: Model) -> Element(Msg) {
  let items =
    model.messages
    |> list.map(fn(msg) { render_message(msg, model.is_streaming) })

  div([class("messages-inner")], items)
}

fn render_message(msg: ChatMessage, is_streaming: Bool) -> Element(Msg) {
  let role_class = case msg.role {
    User -> "message user"
    Assistant -> "message assistant"
    System -> "message system"
  }

  let avatar = case msg.role {
    User -> div([class("message-avatar")], [text("U")])
    Assistant -> div([class("message-avatar")], [text("O")])
    System -> element.none()
  }

  let content_blocks =
    msg.content
    |> list.map(fn(block) { render_content_block(block, is_streaming) })

  let streaming_class = case is_streaming && msg.role == Assistant {
    True -> "streaming-cursor"
    False -> ""
  }

  div(
    [class(role_class)],
    [
      avatar,
      div([class("message-bubble"), class(streaming_class)], content_blocks),
    ],
  )
}

fn render_content_block(block: MessageContent, is_streaming: Bool) -> Element(Msg) {
  case block {
    Text(t) ->
      div([class("text-block")], [render_inline_text(t)])
    Thinking(t) ->
      render_thinking_block(t)
    ToolCall(name: name, arguments: args, result: result) ->
      render_tool_call_block(name, args, result)
    Error(err) ->
      div([class("error-block"), style("color: var(--color-error);")], [
        text("⚠ "),
        text(err),
      ])
  }
}

// ================================================================
// Inline Text (simple markdown-like rendering)
// ================================================================

fn render_inline_text(text: String) -> Element(Msg) {
  // Split on code fences, inline code, and paragraphs.
  let parts = split_text_nodes(text)
  div([], parts)
}

/// Splits raw text into simple rendered chunks.
/// Handles: ```code fences```, `inline code`, and plain paragraphs.
fn split_text_nodes(raw: String) -> List(Element(Msg)) {
  // Simple approach: split on double-newline for paragraphs,
  // and detect code fences.
  let paragraphs = string.split(raw, "\n\n")

  paragraphs
  |> list.map(fn(para) {
    case string.starts_with(string.trim(para), "```") {
      True -> render_code_fence(para)
      False ->
        // Check for inline code within the paragraph.
        render_paragraph_with_inline(para)
    }
  })
}

fn render_paragraph_with_inline(text: String) -> Element(Msg) {
  let parts = split_inline_code(text)
  p([], parts)
}

/// Naive inline-code splitter: splits on `backtick`.
fn split_inline_code(text: String) -> List(Element(Msg)) {
  case string.split(text, "`") {
    [plain, code, rest] ->
      [
        text(plain),
        element.html_raw("<code>" <> html_escape(code) <> "</code>"),
        text(rest),
      ]
    [plain] ->
      [text(plain)]
    parts ->
      // Odd number of backticks — just render as text.
      [text(text)]
  }
}

fn render_code_fence(block: String) -> Element(Msg) {
  // Extract language and code from a fenced block like:
  // ```lang\ncode\n```
  let lines = string.split(block, "\n")

  case lines {
    [first, ..rest] ->
      let lang =
        first
        |> string.drop_left(3)
        |> string.trim()

      let code_lines =
        rest
        |> list.drop_last()
        |> list.map(string.trim)
        |> string.join("\n")

      div(
        [class("code-block")],
        [
          div([class("code-header")], [
            span([], [text(lang)]),
            span([], [text("Copy")]),
          ]),
          pre([class("code-content")], [
            element.html_raw(html_escape(code_lines)),
          ]),
        ],
      )
    _ ->
      p([], [text(block)])
  }
}

fn html_escape(s: String) -> String {
  s
  |> string.replace("&", "&amp;")
  |> string.replace("<", "&lt;")
  |> string.replace(">", "&gt;")
  |> string.replace("\"", "&quot;")
  |> string.replace("'", "&#39;")
}

// ================================================================
// Thinking Block
// ================================================================

fn render_thinking_block(text: String) -> Element(Msg) {
  let display_text = case string.length(text) > 300 {
    True -> string.slice(text, 0, 300) <> "…"
    False -> text
  }

  div(
    [class("thinking-block")],
    [
      div([class("thinking-toggle")], [
        span([], [text("💭 Thinking")]),
        span([], [text(" (click to expand)")]),
      ]),
      div([class("thinking-content"), attribute("data-collapsed", "true")], [
        span([], [text(display_text)]),
      ]),
    ],
  )
}

// ================================================================
// Tool Call Block
// ================================================================

fn render_tool_call_block(
  name: String,
  args: String,
  result: Option(String),
) -> Element(Msg) {
  let status_class = case result {
    Some(_) -> "tool-status completed"
    None -> "tool-status pending"
  }

  let status_label = case result {
    Some(_) -> "Done"
    None -> "Running"
  }

  div(
    [class("tool-block")],
    [
      div([class("tool-header")], [
        span([class("tool-name")], [text(name)]),
        span([class(status_class)], [text(status_label)]),
      ]),
      case result {
        Some(res) ->
          div([class("tool-body")], [
            pre([class("tool-args")], [
              element.html_raw(html_escape(args)),
            ]),
            pre([class("tool-result")], [
              element.html_raw(html_escape(res)),
            ]),
          ])
        None ->
          div([class("tool-body")], [
            pre([class("tool-args")], [
              element.html_raw(html_escape(args)),
            ]),
          ])
      },
    ],
  )
}

// ================================================================
// Tool Status Bar
// ================================================================

fn tool_bar(active_tools: List(ToolState)) -> Element(Msg) {
  case active_tools {
    [] -> element.none()
    tools ->
      div(
        [class("tool-bar")],
        tools
        |> list.map(fn(t) { render_tool_badge(t) }),
      )
  }
}

fn render_tool_badge(tool: ToolState) -> Element(Msg) {
  let spinner = case tool.status {
    model.Running ->
      span([class("spinner")], [])
    _ ->
      element.none()
  }

  div(
    [class("tool-badge")],
    [
      spinner,
      span([], [text(tool.name)]),
    ],
  )
}

// ================================================================
// Input Area
// ================================================================

fn input_area(model: Model) -> Element(Msg) {
  div(
    [class("input-area")],
    [
      div([class("input-wrapper")], [
        textarea([
          class("input-textarea"),
          placeholder("Ask Glas anything…"),
          value(model.input),
          on_input(fn(ev) { model.UpdateInput(event.value(ev)) }),
          on_keydown(handle_input_keydown),
          attribute("rows", "1"),
          attribute("data-auto-resize", "true"),
        ], []),
        div([class("input-footer")], [
          span([class("input-hint")], [
            text("Enter to send • Shift+Enter for new line"),
          ]),
          send_button(model),
        ]),
      ]),
    ],
  )
}

fn send_button(model: Model) -> Element(Msg) {
  let is_disabled = string.trim(model.input) == "" && !model.is_streaming

  case model.is_streaming {
    True ->
      button(
        [
          class("send-btn abort"),
          attribute("aria-label", "Abort generation"),
          on_click(fn(_) { model.Abort }),
        ],
        [svg_icon("square")],
      )
    False ->
      button(
        [
          class("send-btn"),
          attribute("aria-label", "Send message"),
          disabled(is_disabled),
          on_click(fn(_) { model.SubmitPrompt }),
        ],
        [svg_icon("send")],
      )
  }
}

fn handle_input_keydown(ev: event.Event) -> Msg {
  let key = event.key(ev)
  case key {
    "Enter" ->
      case event.modifiers(ev).shift {
        False -> model.SubmitPrompt
        True -> model.NoOp
      }
    _ -> model.NoOp
  }
}

// ================================================================
// Error Toast
// ================================================================

fn maybe_error_toast(error: Option(String)) -> Element(Msg) {
  case error {
    Some(err) ->
      div(
        [class("error-toast"), on_click(fn(_) { model.ClearError })],
        [text(err)],
      )
    None ->
      element.none()
  }
}

// ================================================================
// SVG Icons (inline, no external dependency)
// ================================================================

fn svg_icon(name: String) -> Element(Msg) {
  let path_d = case name {
    "menu" ->
      "M3 12h18M3 6h18M3 18h18"
    "send" ->
      "M22 2L11 13M22 2l-7 20-4-9-9-4 20-7z"
    "square" ->
      "M6 6h12v12H6z"
    "sun" ->
      "M12 1v2M12 21v2M4.22 4.22l1.42 1.42M18.36 18.36l1.42 1.42M1 12h2M21 12h2M4.22 19.78l1.42-1.42M18.36 5.64l1.42-1.42"
    "moon" ->
      "M21 12.79A9 9 0 1111.21 3 7 7 0 0021 12.79z"
    "chevron-left" ->
      "M15 18l-6-6 6-6"
    "chevron-right" ->
      "M9 18l6-6-6-6"
    "plus" ->
      "M12 5v14M5 12h14"
    _ ->
      "M12 12h.01"
  }

  let stroke_width = case name {
    "send" -> "2"
    "square" -> "2"
    _ -> "2"
  }

  let size = "20"
  let stroke_linecap = "round"
  let stroke_linejoin = "round"

  svg.svg(
    [
      attribute("width", size),
      attribute("height", size),
      attribute("viewBox", "0 0 24 24"),
      attribute("fill", "none"),
      attribute("stroke", "currentColor"),
      attribute("stroke-width", stroke_width),
      attribute("stroke-linecap", stroke_linecap),
      attribute("stroke-linejoin", stroke_linejoin),
    ],
    [
      svg.path([attribute("d", path_d)], []),
    ],
  )
}

// ================================================================
// Utility
// ================================================================

fn bool_to_string(b: Bool) -> String {
  case b {
    True -> "true"
    False -> "false"
  }
}

fn text(content: String) -> Element(Msg) {
  element.text(content)
}

external fn element_none() -> Element(Msg) =
  "" "undefined"

// We alias for clarity in the module.
fn element() {
  Nil
}

external fn element_html_raw(html: String) -> Element(Msg) =
  "glas_element" "rawHtml"

// Provide `element.none` as an alias for our external.
pub fn none() -> Element(Msg) {
  element_none()
}

//// Glas Desktop – update function.
////
//// Every user action and incoming agent event is dispatched here.
//// The function returns an updated `Model` and (optionally) a Lustre
//// `Effect` that triggers side-effects such as Wails bridge calls.

import gleam/json
import gleam/result
import gleam/list
import gleam/dict
import lustre/effect

import glas_desktop/model.{
  type Model, type Msg, type ChatMessage, type MessageContent,
  type ToolState, type ToolRunStatus, MessageRole, ToolState, ChatMessage,
}
import glas_desktop/wails/bridge

// ================================================================
// Public API
// ================================================================

/// The central update function. Pattern-matches on `msg`, transforms
/// `model`, and returns any side-effects.
pub fn update(model: Model, msg: Msg) -> #(Model, effect.Effect(Msg)) {
  case msg {
    // ── Input ────────────────────────────────────────────────────
    UpdateInput(text) ->
      #(Model(..model, input: text), effect.none())

    // ── Submit prompt ────────────────────────────────────────────
    SubmitPrompt -> submit_prompt(model)

    // ── Incoming agent event (JSON string) ──────────────────────
    AgentEvent(raw) -> handle_agent_event(model, raw)

    // ── Session lifecycle ───────────────────────────────────────
    SessionStarted(id) ->
      #(Model(..model, session_id: Ok(id), error: None), effect.none())

    SessionError(err) ->
      #(Model(..model, error: Some(err)), auto_clear_error())

    // ── UI toggles ──────────────────────────────────────────────
    ToggleSidebar ->
      #(Model(..model, sidebar_open: !model.sidebar_open), effect.none())

    ToggleTheme ->
      #(
        Model(
          ..model,
          theme: case model.theme {
            model.Dark -> model.Light
            model.Light -> model.Dark
          },
        ),
        set_theme_attribute(model.theme),
      )

    // ── Model selection ─────────────────────────────────────────
    SetModel(name) -> set_model(model, name)

    // ── Abort ───────────────────────────────────────────────────
    Abort -> abort(model)

    // ── Housekeeping ────────────────────────────────────────────
    NoOp -> #(model, effect.none())
    ClearError -> #(Model(..model, error: None), effect.none())
    ScrollToBottom -> scroll_to_bottom(model)
  }
}

// ================================================================
// Helpers
// ================================================================

fn submit_prompt(model: Model) -> #(Model, effect.Effect(Msg)) {
  case model.session_id {
    Ok(session_id) ->
      case string.trim(model.input) {
        "" ->
          #(model, effect.none())
        prompt -> {
          let user_msg =
            ChatMessage(
              id: generate_id(),
              role: User,
              content: [Text(prompt)],
              timestamp: now_millis(),
            )
          #(
            Model(
              ..model,
              messages: list.append(model.messages, [user_msg]),
              input: "",
              is_streaming: True,
              error: None,
            ),
            effect.batch([
              bridge.send_prompt(session_id, prompt),
              scroll_effect(),
            ]),
          )
        }
      }
    Error(_) ->
      #(
        Model(..model, error: Some("No active session — cannot send prompt.")),
        effect.none(),
      )
  }
}

fn set_model(model: Model, name: String) -> #(Model, effect.Effect(Msg)) {
  let cmd = case model.session_id {
    Ok(id) -> bridge.set_model(id, name)
    Error(_) -> effect.none()
  }
  #(Model(..model, model_name: name), cmd)
}

fn abort(model: Model) -> #(Model, effect.Effect(Msg)) {
  let cmd = case model.session_id {
    Ok(id) -> bridge.abort(id)
    Error(_) -> effect.none()
  }
  #(Model(..model, is_streaming: False), cmd)
}

// ================================================================
// Agent event handling
// ================================================================

/// Parse the raw JSON string from the Go event bus and dispatch to the
/// appropriate sub-handler based on the JSON-RPC `method` field.
fn handle_agent_event(model: Model, raw: String) -> #(Model, effect.Effect(Msg)) {
  use json_str <- result.try(json.decode_string(json.from_string(raw)))
  use doc <- result.try(json.decode(
    json.object([#("method", json.string(""))]),
    json_str,
  ))

  let method = dict.get(doc, "method") |> result.unwrap("")

  case method {
    "agent_start" -> on_agent_start(model, doc)
    "message_delta" -> on_message_delta(model, doc)
    "thinking_delta" -> on_thinking_delta(model, doc)
    "tool_execution_start" -> on_tool_start(model, doc)
    "tool_execution_end" -> on_tool_end(model, doc)
    "agent_end" -> on_agent_end(model, doc)
    "error" -> on_error(model, doc)
    "core_log" -> #(model, effect.none())
    _ -> #(model, effect.none())
  }
  |> result.unwrap(or: #(model, effect.none()))
}

// -- agent_start --------------------------------------------------
fn on_agent_start(model: Model, doc: Dict(String, Json)) -> Result(
  #(Model, effect.Effect(Msg)),
  Nil,
) {
  let assistant_msg =
    ChatMessage(
      id: generate_id(),
      role: Assistant,
      content: [],
      timestamp: now_millis(),
    )
  Ok(#(
    Model(..model, messages: list.append(model.messages, [assistant_msg])),
    scroll_effect(),
  ))
}

// -- message_delta ------------------------------------------------
fn on_message_delta(model: Model, doc: Dict(String, Json)) -> Result(
  #(Model, effect.Effect(Msg)),
  Nil,
) {
  let delta = extract_string(doc, "delta")

  let messages = append_to_last_assistant(model.messages, fn(content) {
    case content {
      [Text(existing), ..rest] ->
        [Text(existing <> delta), ..rest]
      _ ->
        [Text(delta), ..content]
    }
  })

  Ok(#(Model(..model, messages: messages), effect.none()))
}

// -- thinking_delta -----------------------------------------------
fn on_thinking_delta(model: Model, doc: Dict(String, Json)) -> Result(
  #(Model, effect.Effect(Msg)),
  Nil,
) {
  let delta = extract_string(doc, "delta")

  let messages = append_to_last_assistant(model.messages, fn(content) {
    case content {
      [Thinking(existing), ..rest] ->
        [Thinking(existing <> delta), ..rest]
      _ ->
        [Thinking(delta), ..content]
    }
  })

  Ok(#(Model(..model, messages: messages), effect.none()))
}

// -- tool_execution_start -----------------------------------------
fn on_tool_start(model: Model, doc: Dict(String, Json)) -> Result(
  #(Model, effect.Effect(Msg)),
  Nil,
) {
  let name = extract_string(doc, "tool_name")
  let args = extract_string(doc, "arguments")

  let tool =
    ToolState(
      name: name,
      status: Running,
      output: None,
    )

  let tool_content = ToolCall(name: name, arguments: args, result: None)

  let messages = append_to_last_assistant(model.messages, fn(content) {
    list.append(content, [tool_content])
  })

  Ok(#(
    Model(
      ..model,
      messages: messages,
      active_tools: list.append(model.active_tools, [tool]),
    ),
    effect.none(),
  ))
}

// -- tool_execution_end -------------------------------------------
fn on_tool_end(model: Model, doc: Dict(String, Json)) -> Result(
  #(Model, effect.Effect(Msg)),
  Nil,
) {
  let name = extract_string(doc, "tool_name")
  let result = extract_string(doc, "result")
  let status_raw = extract_string(doc, "status")
  let failed = status_raw == "error" || status_raw == "failed"

  // Update active_tools
  let active_tools =
    model.active_tools
    |> list.map(fn(t) {
      case t.name == name {
        True ->
          ToolState(
            ..t,
            status: case failed {
              True -> Failed(result)
              False -> Completed
            },
            output: Some(result),
          )
        False -> t
      }
    })

  // Update the ToolCall content in the last assistant message
  let messages =
    model.messages
    |> list.map(fn(msg) {
      case msg.role {
        Assistant -> {
          let updated_content =
            msg.content
            |> list.map(fn(c) {
              case c {
                ToolCall(n, args, _) if n == name ->
                  ToolCall(name: n, arguments: args, result: Some(result))
                other -> other
              }
            })
          ChatMessage(..msg, content: updated_content)
        }
        _ -> msg
      }
    })

  Ok(#(Model(..model, messages: messages, active_tools: active_tools), effect.none()))
}

// -- agent_end ----------------------------------------------------
fn on_agent_end(model: Model, _doc: Dict(String, Json)) -> Result(
  #(Model, effect.Effect(Msg)),
  Nil,
) {
  Ok(#(Model(..model, is_streaming: False), effect.none()))
}

// -- error --------------------------------------------------------
fn on_error(model: Model, doc: Dict(String, Json)) -> Result(
  #(Model, effect.Effect(Msg)),
  Nil,
) {
  let message = extract_string(doc, "message")
  Ok(#(
    Model(..model, is_streaming: False, error: Some(message)),
    auto_clear_error(),
  ))
}

// ================================================================
// Message mutation helpers
// ================================================================

/// Transform the content list of the last assistant message. If the last
/// message is not from the assistant, the function is a no-op.
fn append_to_last_assistant(
  messages: List(ChatMessage),
  transform: fn(List(MessageContent)) -> List(MessageContent),
) -> List(ChatMessage) {
  case list.reverse(messages) {
    [ChatMessage(role: Assistant, content: content, ..) as head, ..rest] -> {
      let updated = ChatMessage(..head, content: transform(content))
      list.reverse([updated, ..rest])
    }
    _ -> messages
  }
}

// ================================================================
// JSON extraction helpers
// ================================================================

fn extract_string(doc: Dict(String, Json), key: String) -> String {
  doc
  |> dict.get(key)
  |> result.then(fn(v) { json.decode_string(v) })
  |> result.unwrap("")
}

// ================================================================
// ID / time helpers
// ================================================================

/// Generate a pseudo-unique 16-character hex identifier.
pub fn generate_id() -> String {
  // We use the JS crypto API when available; otherwise fall back to a
  // timestamp-based approach.
  random_hex_id()
}

external fn random_hex_id() -> String =
  "glas_utils" "randomHexId"

external fn now_millis() -> Int =
  "glas_utils" "nowMillis"

// ================================================================
// Effect helpers
// ================================================================

/// Scroll the message list to the bottom.
fn scroll_to_bottom(model: Model) -> #(Model, effect.Effect(Msg)) {
  #(model, scroll_effect())
}

fn scroll_effect() -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    dispatch(ScrollToBottom)
    // The actual DOM scroll is handled in the view via a post-update hook.
   Nil
  })
}

/// Return an effect that automatically clears the error toast after 5 s.
fn auto_clear_error() -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    // Schedule a JS setTimeout to clear the error.
    _clear_error_after(dispatch, 5000)
    Nil
  })
}

external fn _clear_error_after(dispatch: fn(Msg) -> Nil, ms: Int) -> Nil =
  "glas_utils" "clearErrorAfter"

/// Return an effect that updates the `data-theme` attribute on `<html>`.
fn set_theme_attribute(current: model.Theme) -> effect.Effect(Msg) {
  effect.from(fn(_dispatch) {
    let theme_str = case current {
      model.Dark -> "light"
      model.Light -> "dark"
    }
    _set_html_theme(theme_str)
    Nil
  })
}

external fn _set_html_theme(theme: String) -> Nil =
  "glas_utils" "setHtmlTheme"

// ================================================================
// Start-session effect (bridges model → bridge)
// ================================================================

/// Overwrite the placeholder `do_start_session` in `model.gleam` via
/// a compile-time public function that the model can call.
pub fn do_start_session(model_name: String) -> effect.Effect(Msg) {
  bridge.start_session(model_name)
}

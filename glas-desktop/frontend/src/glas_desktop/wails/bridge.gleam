//// Glas Desktop – Wails bridge.
////
//// Provides Lustre `Effect` wrappers around Wails `Call` bindings so
//// that the Gleam frontend can invoke Go methods on `AgentService`
//// using idiomatic, type-safe Lustre code.

import gleam/json
import gleam/javascript/promise
import lustre/effect
import glas_desktop/model.{type Msg}

// ================================================================
// Low-level Wails Call binding
// ================================================================

/// Call a bound Go method by name with a list of JSON arguments.
/// This maps directly to `window.wails.Call(methodName, ...args)` which
/// returns a `Promise<any>`.
pub external fn call_raw(
  method_name: String,
  args: Array(json.Json),
) -> promise.Promise(json.Json) =
  "wails" "Call"

// ================================================================
// AgentService method wrappers
// ================================================================

/// Start a new session with the given model name.
pub fn start_session(model_name: String) -> effect.Effect(Msg) {
  let config_json =
    json.object([
      #("model", json.string(model_name)),
      #("temperature", json.float(0.7)),
      #("max_tokens", json.int(4096)),
      #("system_prompt", json.string("You are Glas, a helpful coding assistant.")),
    ])

  let args = array.from_list([config_json])

  effect.from_promise(
    fn() { call_raw("AgentService.StartSession", args) },
    fn(result) {
      case result {
        Ok(json_val) ->
          case json.decode_string(json_val) {
            Ok(id) -> model.SessionStarted(id)
            Error(_) -> model.SessionError("Invalid session ID returned from backend")
          }
        Error(err) -> model.SessionError("Failed to start session: " <> err)
      }
    },
  )
}

/// Send a user prompt to the core agent for the given session.
pub fn send_prompt(session_id: String, prompt: String) -> effect.Effect(Msg) {
  let args = array.from_list([json.string(session_id), json.string(prompt)])

  effect.from_promise(
    fn() { call_raw("AgentService.SendPrompt", args) },
    fn(result) {
      case result {
        Ok(_) -> model.NoOp
        Error(err) -> model.SessionError("Failed to send prompt: " <> err)
      }
    },
  )
}

/// Abort the current in-flight generation.
pub fn abort(session_id: String) -> effect.Effect(Msg) {
  let args = array.from_list([json.string(session_id)])

  effect.from_promise(
    fn() { call_raw("AgentService.Abort", args) },
    fn(result) {
      case result {
        Ok(_) -> model.NoOp
        Error(err) -> model.SessionError("Failed to abort: " <> err)
      }
    },
  )
}

/// Switch the LLM model for an active session.
pub fn set_model(session_id: String, model_name: String) -> effect.Effect(Msg) {
  let args = array.from_list([json.string(session_id), json.string(model_name)])

  effect.from_promise(
    fn() { call_raw("AgentService.SetModel", args) },
    fn(result) {
      case result {
        Ok(_) -> model.NoOp
        Error(err) -> model.SessionError("Failed to set model: " <> err)
      }
    },
  )
}

/// Request context compaction for a session.
pub fn compact(session_id: String) -> effect.Effect(Msg) {
  let args = array.from_list([json.string(session_id)])

  effect.from_promise(
    fn() { call_raw("AgentService.Compact", args) },
    fn(result) {
      case result {
        Ok(_) -> model.NoOp
        Error(err) -> model.SessionError("Failed to compact: " <> err)
      }
    },
  )
}

/// List all active sessions (returns JSON array string).
pub fn list_sessions() -> effect.Effect(Msg) {
  let args = array.from_list([])

  effect.from_promise(
    fn() { call_raw("AgentService.ListSessions", args) },
    fn(result) {
      case result {
        Ok(_) -> model.NoOp
        Error(err) -> model.SessionError("Failed to list sessions: " <> err)
      }
    },
  )
}

/// Get the current state of a session (returns JSON string).
pub fn get_state(session_id: String) -> effect.Effect(Msg) {
  let args = array.from_list([json.string(session_id)])

  effect.from_promise(
    fn() { call_raw("AgentService.GetState", args) },
    fn(result) {
      case result {
        Ok(_) -> model.NoOp
        Error(err) -> model.SessionError("Failed to get state: " <> err)
      }
    },
  )
}

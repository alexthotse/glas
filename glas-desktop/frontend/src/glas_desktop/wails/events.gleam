//// Glas Desktop – event subscription bridge.
////
//// Wails emits Go-side events via `application.EmitEvent`. On the JS
//// side we subscribe using the Wails runtime's `EventsOn` helper and
//// forward received events into the Lustre dispatch loop.

import gleam/javascript/promise
import lustre/effect
import glas_desktop/model.{type Msg}

// ================================================================
// Wails runtime event subscription
// ================================================================

/// Subscribe to Wails runtime events with a given event name.
/// The callback receives the raw event data as a string.
///
/// This wraps `runtime.EventsOn(eventName, callback)` from the Wails JS
/// runtime which is globally available at `window.wails_runtime` (v3) or
/// `window.runtime` (v2).
external fn runtime_events_on(event_name: String, callback: fn(String) -> Nil) -> Nil =
  "$wails_runtime" "EventsOn"

/// Subscribe to a specific Wails event and dispatch it as a Lustre `Msg`.
/// Returns an effect that will be run once during application startup.
pub fn subscribe_to_agent_events(dispatch: fn(Msg) -> Nil) -> effect.Effect(Msg) {
  effect.from(fn(_dispatch) {
    let callback = fn(event_data: String) {
      dispatch(model.AgentEvent(event_data))
    }
    runtime_events_on("agent_event", callback)
    Nil
  })
}

// ================================================================
// Utility: DOM helpers used by the update module
// ================================================================

/// Set the `data-theme` attribute on the `<html>` element.
external fn set_html_theme(theme: String) -> Nil =
  "glas_utils" "setHtmlTheme"

/// Schedule a function call after a delay using `setTimeout`.
external fn clear_error_after(dispatch: fn(Msg) -> Nil, ms: Int) -> Nil =
  "glas_utils" "clearErrorAfter"

/// Scroll the messages container to the bottom.
external fn scroll_messages_to_bottom() -> Nil =
  "glas_utils" "scrollMessagesToBottom"

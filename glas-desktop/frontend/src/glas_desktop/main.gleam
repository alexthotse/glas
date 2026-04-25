//// Glas Desktop – application entry point.
////
//// Initialises the Lustre application, wires up the Wails event bridge,
//// and mounts onto the `[data-lustre-app]` element in `index.html`.

import glas_desktop/model
import glas_desktop/update
import glas_desktop/view
import glas_desktop/wails/events
import lustre
import lustre/effect

/// Bootstrap the application. Called from `index.html` via the module
/// import.
pub fn main() {
  let app =
    lustre.application({
      init: init,
      update: update.update,
      view: view.view,
    })

  lustre.start(app, "#app")
}

/// Custom init that wires up the Wails event subscription after the
/// initial model/effect pair is created.
fn init() -> #(model.Model, effect.Effect(model.Msg)) {
  let base_model = model.Model(
    session_id: model.Error(Nil),
    messages: [],
    input: "",
    is_streaming: model.False,
    active_tools: [],
    error: model.None,
    sidebar_open: model.True,
    model_name: "gpt-4",
    theme: model.Dark,
  )

  // We start a session and subscribe to events simultaneously.
  let session_effect = update.do_start_session("gpt-4")

  // The event subscription needs a dispatch reference which we can only
  // obtain inside an effect. We use a combined batch:
  let event_effect =
    effect.from(fn(dispatch) {
      events.subscribe_to_agent_events(dispatch)
      Nil
    })

  #(base_model, effect.batch([session_effect, event_effect]))
}

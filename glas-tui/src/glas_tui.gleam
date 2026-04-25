//// Glas TUI — Terminal interface for the Glas AI coding assistant.
////
//// This is the main entry point for the `glas-tui` package. It starts
//// the Shore-based TUI application using the TEA (The Elm Architecture)
//// pattern, wiring together the model, update, and view layers.
////
//// ## Architecture
////
//// The application follows TEA strictly:
//// - **Model** (`glas_tui/model`): Application state, message types, and init
//// - **Update** (`glas_tui/update`): State transition logic for every message
//// - **View** (`glas_tui/view`): Renders the model to Shore UI nodes
//// - **RPC** (`glas_tui/rpc`): Core agent subprocess communication
////
//// ## Usage
////
//// ```sh
//// cd glas-tui
//// gleam run
//// ```
////
//// ## Key Bindings
////
//// - `Enter` — Send prompt / Submit
//// - `Escape` — Cancel input / Quit (when empty)
//// - `Ctrl+C` — Force quit
//// - `Ctrl+U` — Clear input line
//// - `↑/↓` — Scroll messages
//// - `PageUp/PageDown` — Scroll by half-page
//// - `i` — Enter Insert mode (Normal mode only)
//// - `q` — Quit (Normal mode only)
//// - `c` — Compact conversation (Normal mode only)

import glas_tui/model.{type Model, type Msg}
import glas_tui/update
import glas_tui/view

/// Main entry point for the Glas TUI application.
///
/// Starts the Shore event loop with our TEA triple:
/// - `model.init` creates the initial state and first commands
/// - `update.update` processes messages and produces state transitions
/// - `view.view` renders the current state to the terminal
pub fn main() {
  shore.start(model.init, update.update, view.view)
}

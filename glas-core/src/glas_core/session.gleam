import gleam/dict
import gleam/list
import gleam/option
import gleam/order
import glas_core/message.{type Message, type Role, Message, System}
import glas_core/agent.{type AgentConfig}

/// A conversation session that tracks messages, model, and configuration.
pub type Session {
  Session(
    id: String,
    messages: List(Message),
    created_at: Int,
    updated_at: Int,
    model: String,
    config: AgentConfig,
  )
}

/// An in-memory store for managing multiple sessions.
pub type SessionStore {
  SessionStore(
    sessions: Dict(String, Session),
    active_session: Option(String),
  )
}

// ── Session Functions ───────────────────────────────────────────────────────

/// Create a new session with the given model and configuration.
pub fn new_session(model: String, config: AgentConfig) -> Session {
  Session(
    id: generate_id(),
    messages: [],
    created_at: now_ms(),
    updated_at: now_ms(),
    model: model,
    config: config,
  )
}

/// Create a new session with a specific ID (for testing or restoration).
pub fn new_session_with_id(model: String, config: AgentConfig, id: String) -> Session {
  Session(
    id: id,
    messages: [],
    created_at: now_ms(),
    updated_at: now_ms(),
    model: model,
    config: config,
  )
}

/// Add a message to a session. The message is appended to the end of the list
/// and the session's updated_at timestamp is refreshed.
pub fn add_message(session: Session, message: Message) -> Session {
  Session(
    ..session,
    messages: list.append(session.messages, [message]),
    updated_at: now_ms(),
  )
}

/// Add a message to the beginning of the session's message list.
/// Useful for prepending system prompts.
pub fn prepend_message(session: Session, message: Message) -> Session {
  Session(
    ..session,
    messages: [message, ..session.messages],
    updated_at: now_ms(),
  )
}

/// Get the number of messages in a session.
pub fn message_count(session: Session) -> Int {
  list.length(session.messages)
}

/// Get the last message in a session, if any.
pub fn last_message(session: Session) -> Option(Message) {
  case session.messages {
    [] -> option.None
    messages -> {
      case list.last(messages) {
        Ok(msg) -> option.Some(msg)
        Error(_) -> option.None
      }
    }
  }
}

/// Compact the messages in a session by replacing older messages with a summary.
/// Keeps the system messages and the most recent messages (after `keep_recent`).
/// All messages in between are replaced with a single summary message.
pub fn compact_messages(
  session: Session,
  summary: String,
  keep_recent count: Int,
) -> Session {
  let messages = session.messages

  // Separate system messages from the rest
  let system_messages =
    messages
    |> list.filter(fn(msg) {
      case msg.role {
        System -> True
        _ -> False
      }
    })

  let non_system_messages =
    messages
    |> list.filter(fn(msg) {
      case msg.role {
        System -> False
        _ -> True
      }
    })

  let total_non_system = list.length(non_system_messages)
  let to_summarize_count =
    case total_non_system > count {
      True -> total_non_system - count
      False -> 0
    }

  let _to_summarize = list.take(non_system_messages, to_summarize_count)
  let to_keep = list.drop(non_system_messages, to_summarize_count)

  let summary_message =
    Message(
      id: generate_id(),
      role: System,
      content: [message.Text("[Conversation Summary] " <> summary)],
      model: session.model,
      created_at: now_ms(),
    )

  let compacted = list.append(system_messages, [summary_message, ..to_keep])

  Session(
    ..session,
    messages: compacted,
    updated_at: now_ms(),
  )
}

/// Simple compaction: replace all non-system messages with a summary.
pub fn compact_messages_simple(session: Session, summary: String) -> Session {
  compact_messages(session, summary, 0)
}

/// Update the model for a session.
pub fn set_model(session: Session, model: String) -> Session {
  Session(..session, model: model, updated_at: now_ms())
}

/// Update the configuration for a session.
pub fn set_config(session: Session, config: AgentConfig) -> Session {
  Session(..session, config: config, updated_at: now_ms())
}

/// Clear all messages from a session (except system messages).
pub fn clear_messages(session: Session) -> Session {
  let system_messages =
    session.messages
    |> list.filter(fn(msg) {
      case msg.role {
        System -> True
        _ -> False
      }
    })
  Session(..session, messages: system_messages, updated_at: now_ms())
}

/// Get messages formatted for sending to the LLM (all messages in order).
pub fn messages_for_llm(session: Session) -> List(Message) {
  session.messages
}

// ── Session Store Functions ─────────────────────────────────────────────────

/// Create a new empty session store.
pub fn store_create() -> SessionStore {
  SessionStore(sessions: dict.new(), active_session: option.None)
}

/// Add a session to the store.
pub fn store_add(store: SessionStore, session: Session) -> SessionStore {
  let sessions = dict.insert(store.sessions, session.id, session)
  let active =
    case store.active_session {
      option.None -> option.Some(session.id)
      _ -> store.active_session
    }
  SessionStore(sessions: sessions, active_session: active)
}

/// Remove a session from the store.
pub fn store_remove(store: SessionStore, id: String) -> SessionStore {
  let sessions = dict.delete(store.sessions, id)
  let active =
    case store.active_session {
      option.Some(active_id) if active_id == id -> option.None
      _ -> store.active_session
    }
  SessionStore(sessions: sessions, active_session: active)
}

/// Get a session by ID from the store.
pub fn store_get(store: SessionStore, id: String) -> Result(Session, String) {
  case dict.get(store.sessions, id) {
    Ok(session) -> Ok(session)
    Error(Nil) -> Error("Session not found: " <> id)
  }
}

/// Get the active session from the store.
pub fn store_active(store: SessionStore) -> Result(Session, String) {
  case store.active_session {
    option.Some(id) -> store_get(store, id)
    option.None -> Error("No active session")
  }
}

/// Set the active session by ID.
pub fn store_set_active(store: SessionStore, id: String) -> SessionStore {
  case dict.get(store.sessions, id) {
    Ok(_) -> SessionStore(..store, active_session: option.Some(id))
    Error(_) -> store
  }
}

/// List all sessions in the store, ordered by most recently updated first.
pub fn store_list(store: SessionStore) -> List(Session) {
  store.sessions
  |> dict.values
  |> list.sort_by(fn(a, b) {
    case a.updated_at > b.updated_at {
      True -> order.Gt
      False -> order.Lt
    }
  })
}

/// Get the number of sessions in the store.
pub fn store_count(store: SessionStore) -> Int {
  dict.size(store.sessions)
}

/// Update a session in the store (replaces the existing session with the same ID).
pub fn store_update(
  store: SessionStore,
  session: Session,
) -> Result(SessionStore, String) {
  case dict.has_key(store.sessions, session.id) {
    True -> {
      let sessions = dict.insert(store.sessions, session.id, session)
      Ok(SessionStore(..store, sessions: sessions))
    }
    False -> Error("Session not found: " <> session.id)
  }
}

// ── ID Generation ───────────────────────────────────────────────────────────

/// Generate a unique session ID using timestamp and unique integer.
pub fn generate_id() -> String {
  let ts = erlang.system_time(erlang.Millisecond)
  let uniq = erlang.unique_integer([erlang.Positive, erlang.Monotonic])
  "sess-" <> int.to_base36(ts) <> "-" <> int.to_base36(uniq)
}

/// Get the current timestamp in milliseconds.
fn now_ms() -> Int {
  erlang.system_time(erlang.Millisecond)
}

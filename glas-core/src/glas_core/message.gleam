//// Message types for the Glas AI coding assistant.
//// Defines the core data structures for conversation messages,
//// roles, and content blocks used across the system.

import gleam/json

/// The role of a participant in a conversation.
pub type Role {
  User
  Assistant
  System
}

/// A block of content within a message.
pub type Content {
  Text(text: String)
  Thinking(text: String)
  ToolCall(name: String, id: String, arguments: String)
  ToolResult(tool_call_id: String, content: String)
  Error(message: String)
}

/// A complete conversation message.
pub type Message {
  Message(
    id: String,
    role: Role,
    content: List(Content),
    timestamp: Int,
  )
}

/// JSON-RPC notification event types from the agent loop.
pub type AgentEvent {
  AgentStart
  MessageDelta(text: String)
  ThinkingDelta(text: String)
  ToolExecutionStart(tool_name: String, tool_call_id: String)
  ToolExecutionEnd(tool_call_id: String, result: String)
  AgentEnd
  Error(message: String)
}

/// Parse a Role from a JSON string value.
pub fn parse_role(raw: String) -> Result(Role, String) {
  case raw {
    "user" -> Ok(User)
    "assistant" -> Ok(Assistant)
    "system" -> Ok(System)
    other -> Error("Unknown role: " <> other)
  }
}

/// Serialize a Role to a JSON string value.
pub fn role_to_string(role: Role) -> String {
  case role {
    User -> "user"
    Assistant -> "assistant"
    System -> "system"
  }
}

/// Serialize a Role to a JSON value.
pub fn role_to_json(role: Role) -> json.Json {
  json.string(role_to_string(role))
}

/// Parse a Content block from JSON.
pub fn parse_content(json_data: json.Json) -> Result(Content, String) {
  case json_data {
    json.Object(fields) -> {
      let assert Ok(json.String(block_type)) = dict.get(fields, "type")
      case block_type {
        "text" -> {
          let text = fields
            |> dict.get("text")
            |> result.unwrap(json.string(""))
          Ok(Text(text:))
        }
        "thinking" -> {
          let text = fields
            |> dict.get("text")
            |> result.unwrap(json.string(""))
          Ok(Thinking(text:))
        }
        "tool_call" -> {
          let name = fields
            |> dict.get("name")
            |> result.unwrap(json.string(""))
          let id = fields
            |> dict.get("id")
            |> result.unwrap(json.string(""))
          let arguments = fields
            |> dict.get("arguments")
            |> result.unwrap(json.string("{}"))
          Ok(ToolCall(name:, id:, arguments:))
        }
        "tool_result" -> {
          let tool_call_id = fields
            |> dict.get("tool_call_id")
            |> result.unwrap(json.string(""))
          let content = fields
            |> dict.get("content")
            |> result.unwrap(json.string(""))
          Ok(ToolResult(tool_call_id:, content:))
        }
        "error" -> {
          let message = fields
            |> dict.get("message")
            |> result.unwrap(json.string("Unknown error"))
          Ok(Error(message:))
        }
        other -> Error("Unknown content type: " <> other)
      }
    }
    _ -> Error("Content must be a JSON object")
  }
}

/// Parse an AgentEvent from a JSON-RPC notification.
pub fn parse_agent_event(method: String, params: json.Json) -> Result(
  AgentEvent,
  String,
) {
  case method {
    "agent_start" -> Ok(AgentStart)
    "message_delta" -> {
      let text = params
        |> json.decode(field("text", json.string))
        |> result.unwrap("")
      Ok(MessageDelta(text:))
    }
    "thinking_delta" -> {
      let text = params
        |> json.decode(field("text", json.string))
        |> result.unwrap("")
      Ok(ThinkingDelta(text:))
    }
    "tool_execution_start" -> {
      let assert Ok(json.Object(fields)) = params
      let tool_name = fields
        |> dict.get("tool_name")
        |> result.unwrap(json.string(""))
      let tool_call_id = fields
        |> dict.get("tool_call_id")
        |> result.unwrap(json.string(""))
      Ok(ToolExecutionStart(tool_name:, tool_call_id:))
    }
    "tool_execution_end" -> {
      let assert Ok(json.Object(fields)) = params
      let tool_call_id = fields
        |> dict.get("tool_call_id")
        |> result.unwrap(json.string(""))
      let result = fields
        |> dict.get("result")
        |> result.unwrap(json.string(""))
      Ok(ToolExecutionEnd(tool_call_id:, result:))
    }
    "agent_end" -> Ok(AgentEnd)
    "error" -> {
      let message = params
        |> json.decode(field("message", json.string))
        |> result.unwrap("Unknown error")
      Ok(Error(message:))
    }
    other -> Error("Unknown agent event: " <> other)
  }
}

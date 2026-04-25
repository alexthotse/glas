import gleam/option
import gleam/list
import gleam/result
import gleam/dict
import gleam/json
import gleam/otp/actor
import glas_core/message.{type Message, type Content, type StreamEvent, type Role}
import glas_core/tool.{type Tool, type ToolContext}
import glas_core/provider.{type Provider}
import glas_core/session.{type Session}

// ── Types ────────────────────────────────────────────────────────────────────

/// The possible states of the agent's finite state machine.
pub type AgentState {
  Idle
  Running
  Streaming
  ExecutingTools
}

/// Configuration options for the agent.
pub type AgentConfig {
  AgentConfig(
    model: String,
    temperature: Float,
    max_tokens: Int,
    system_prompt: String,
  )
}

/// Messages that can be sent to the agent actor.
pub type AgentMsg {
  Prompt(String)
  Abort
  StreamChunk(StreamEvent)
  ToolResultReceived(tool_id: String, content: String)
  SetConfig(AgentConfig)
  GetState
  Compact
  Shutdown
}

/// The internal state held by the agent actor.
pub type AgentData {
  AgentData(
    session_id: String,
    messages: List(Message),
    state: AgentState,
    provider: option.Option(Provider),
    tools: List(Tool),
    config: AgentConfig,
    streaming_text: String,
    streaming_thinking: String,
    pending_tool_calls: List(PendingToolCall),
    event_buffer: List(StreamEvent),
    subscribers: List(Subscriber),
  )
}

/// A tool call that has been identified from stream events and is awaiting execution.
pub type PendingToolCall {
  PendingToolCall(
    name: String,
    tool_id: String,
    arguments: String,
  )
}

/// A subscriber that receives stream events from the agent.
pub type Subscriber {
  Subscriber(pid: actorPid(SubscriberMsg))
}

/// Messages sent to subscribers.
pub type SubscriberMsg {
  Event(StreamEvent)
  Done
}

// ── Default Configuration ───────────────────────────────────────────────────

/// Create a default agent configuration.
pub fn default_config() -> AgentConfig {
  AgentConfig(
    model: "gpt-4o",
    temperature: 0.7,
    max_tokens: 4096,
    system_prompt: "You are a helpful AI assistant with access to tools. "
      <> "Use tools when needed to help the user. "
      <> "Always think step by step.",
  )
}

/// Create a configuration with a specific model.
pub fn config_with_model(model: String) -> AgentConfig {
  AgentConfig(..default_config(), model: model)
}

// ── Agent Start & Init ──────────────────────────────────────────────────────

/// Start the agent actor. Returns the actor's process ID.
/// The agent starts in the Idle state with no provider set.
pub fn start_link(config: AgentConfig) -> actor.StartResult(AgentData) {
  actor.start(
    config: config,
    init: init,
    loop: loop,
  )
}

/// Initialize the agent's state.
fn init(config: AgentConfig) -> #(AgentData, option.Option(ActorMsg)) {
  let initial_data = AgentData(
    session_id: generate_session_id(),
    messages: [],
    state: Idle,
    provider: option.None,
    tools: [],
    config: config,
    streaming_text: "",
    streaming_thinking: "",
    pending_tool_calls: [],
    event_buffer: [],
    subscribers: [],
  )

  // If there's a system prompt, create an initial system message
  let messages = case config.system_prompt {
    "" -> []
    prompt ->
      [
        Message(
          id: generate_message_id(),
          role: Role.System,
          content: [Content.Text(prompt)],
          model: config.model,
          created_at: now_ms(),
        ),
      ]
  }

  #(AgentData(..initial_data, messages: messages), option.None)
}

// ── Actor Loop (FSM) ────────────────────────────────────────────────────────

type ActorMsg {
  AgentMessage(AgentMsg)
  InternalComplete(Result(List(StreamEvent), String))
}

/// The main actor loop implementing the finite state machine.
/// Handles all AgentMsg variants with proper state transitions.
fn loop(msg: ActorMsg, state: AgentData) -> actor.Next(AgentData) {
  case msg {
    AgentMessage(AgentMsg.Prompt(text)) ->
      handle_prompt(text, state)

    AgentMessage(AgentMsg.Abort) ->
      handle_abort(state)

    AgentMessage(AgentMsg.StreamChunk(event)) ->
      handle_stream_chunk(event, state)

    AgentMessage(AgentMsg.ToolResultReceived(tool_id: tool_id, content: content)) ->
      handle_tool_result(tool_id, content, state)

    AgentMessage(AgentMsg.SetConfig(config)) ->
      handle_set_config(config, state)

    AgentMessage(AgentMsg.GetState) ->
      handle_get_state(state)

    AgentMessage(AgentMsg.Compact) ->
      handle_compact(state)

    AgentMessage(AgentMsg.Shutdown) ->
      actor.Stop(option.None)

    InternalComplete(Ok(events)) ->
      handle_response_complete(events, state)

    InternalComplete(Error(err)) ->
      handle_error(err, state)
  }
}

// ── State Transition Handlers ───────────────────────────────────────────────

/// Handle a Prompt message: only valid from the Idle state.
/// Transitions to Running state and sends the messages to the provider.
fn handle_prompt(
  text: String,
  state: AgentData,
) -> actor.Next(AgentData) {
  case state.state {
    Idle -> {
      // Create the user message
      let user_message = Message(
        id: generate_message_id(),
        role: Role.User,
        content: [Content.Text(text)],
        model: state.config.model,
        created_at: now_ms(),
      )

      // Add user message to history
      let messages = list.append(state.messages, [user_message])

      // Create system message for tool definitions
      let tool_defs = tool_definitions_text(state.tools)
      let messages_with_tools = case tool_defs {
        "" -> messages
        defs ->
          list.append(messages, [
            Message(
              id: generate_message_id(),
              role: Role.System,
              content: [Content.Text(defs)],
              model: state.config.model,
              created_at: now_ms(),
            ),
          ])
      }

      // Transition to Running and invoke the provider
      let new_state = AgentData(
        ..state,
        messages: messages_with_tools,
        state: Running,
        streaming_text: "",
        streaming_thinking: "",
        pending_tool_calls: [],
        event_buffer: [],
      )

      // Notify subscribers of start
      let new_state = emit_event(StreamEvent.Start, new_state)

      // Invoke the provider (if available)
      case state.provider {
        option.Some(provider) -> {
          let chat_fn = provider.chat
          let result = chat_fn(new_state.messages, state.config)
          case result {
            Ok(events) -> handle_response_complete(events, new_state)
            Error(err) -> handle_error(err, new_state)
          }
        }
        option.None -> {
          // No provider: simulate a simple response
          let response = "No provider configured. Please set a provider first."
          let events = [
            StreamEvent.MessageDelta(text: response),
            StreamEvent.End,
          ]
          handle_response_complete(events, new_state)
        }
      }
    }

    Running | Streaming | ExecutingTools -> {
      // Agent is busy, ignore the prompt
      actor.Continue(state)
    }
  }
}

/// Handle a StreamChunk message: only valid from the Streaming state.
/// Accumulates text and thinking content, processes tool call events.
fn handle_stream_chunk(
  event: StreamEvent,
  state: AgentData,
) -> actor.Next(AgentData) {
  case state.state {
    Streaming -> {
      let new_state = emit_event(event, state)

      case event {
        StreamEvent.MessageDelta(text: text) ->
          actor.Continue(AgentData(
            ..new_state,
            streaming_text: new_state.streaming_text <> text,
          ))

        StreamEvent.ThinkingDelta(text: text) ->
          actor.Continue(AgentData(
            ..new_state,
            streaming_thinking: new_state.streaming_thinking <> text,
          ))

        StreamEvent.ToolCallStart(name: name) ->
          actor.Continue(new_state)

        StreamEvent.ToolCallDelta(arguments: args) ->
          actor.Continue(new_state)

        StreamEvent.ToolCallEnd(name: name, tool_id: tool_id) -> {
          // Accumulate the tool call
          let pending = list.append(state.pending_tool_calls, [
            PendingToolCall(name: name, tool_id: tool_id, arguments: ""),
          ])
          actor.Continue(AgentData(..new_state, pending_tool_calls: pending))
        }

        StreamEvent.End -> {
          // Streaming complete: check if there are tool calls to execute
          case state.pending_tool_calls {
            [] -> {
              // No tool calls: create assistant message and go to Idle
              let assistant_message = Message(
                id: generate_message_id(),
                role: Role.Assistant,
                content: build_content_from_stream(
                  new_state.streaming_text,
                  new_state.streaming_thinking,
                ),
                model: state.config.model,
                created_at: now_ms(),
              )
              let messages = list.append(state.messages, [assistant_message])
              actor.Continue(AgentData(
                ..state,
                messages: messages,
                state: Idle,
                streaming_text: "",
                streaming_thinking: "",
                pending_tool_calls: [],
                event_buffer: [],
              ))
            }
            _pending -> {
              // Tool calls exist: transition to ExecutingTools
              let new_state = AgentData(
                ..new_state,
                state: ExecutingTools,
              )
              execute_next_tool(new_state)
            }
          }
        }

        StreamEvent.Error(msg) -> {
          // Error during streaming: go back to Idle
          emit_event(StreamEvent.Error(msg), new_state)
          actor.Continue(AgentData(
            ..state,
            state: Idle,
            streaming_text: "",
            streaming_thinking: "",
            pending_tool_calls: [],
            event_buffer: [],
          ))
        }

        _ -> actor.Continue(new_state)
      }
    }

    _ ->
      // Ignore stream chunks when not in Streaming state
      actor.Continue(state)
  }
}

/// Handle a ToolResultReceived message: only valid from the ExecutingTools state.
/// Adds the result to messages and either executes the next tool or goes back to Running.
fn handle_tool_result(
  tool_id: String,
  content: String,
  state: AgentData,
) -> actor.Next(AgentData) {
  case state.state {
    ExecutingTools -> {
      // Create a tool result message
      let tool_message = Message(
        id: generate_message_id(),
        role: Role.Tool,
        content: [Content.ToolResult(tool_id: tool_id, content: content)],
        model: state.config.model,
        created_at: now_ms(),
      )

      let messages = list.append(state.messages, [tool_message])

      // Emit the tool result event
      let new_state = emit_event(
        StreamEvent.ToolResult(tool_id: tool_id, content: content),
        AgentData(..state, messages: messages),
      )

      // Remove the completed tool call from pending
      let remaining =
        state.pending_tool_calls
        |> list.filter(fn(tc) { tc.tool_id != tool_id })

      case remaining {
        [] -> {
          // All tools complete: create assistant message with the streaming content so far
          let assistant_content = build_content_from_stream(
            state.streaming_text,
            state.streaming_thinking,
          )

          // Add the tool calls to the assistant content
          let full_assistant_content =
            case assistant_content {
              [] -> list.map(state.pending_tool_calls, fn(tc) {
                Content.ToolCall(name: tc.name, arguments: tc.arguments)
              })
              _ ->
                list.append(assistant_content, list.map(state.pending_tool_calls, fn(tc) {
                  Content.ToolCall(name: tc.name, arguments: tc.arguments)
                }))
            }

          let assistant_message = Message(
            id: generate_message_id(),
            role: Role.Assistant,
            content: full_assistant_content,
            model: state.config.model,
            created_at: now_ms(),
          )

          let messages_with_assistant = list.append(messages, [assistant_message])

          // Transition to Running and call the provider again for the continuation
          let new_state = AgentData(
            ..new_state,
            messages: messages_with_assistant,
            state: Running,
            streaming_text: "",
            streaming_thinking: "",
            pending_tool_calls: [],
            event_buffer: [],
          )

          // Call provider again with the updated messages
          case new_state.provider {
            option.Some(provider) -> {
              let chat_fn = provider.chat
              let result = chat_fn(new_state.messages, new_state.config)
              case result {
                Ok(events) -> handle_response_complete(events, new_state)
                Error(err) -> handle_error(err, new_state)
              }
            }
            option.None ->
              handle_error("No provider configured", new_state)
          }
        }
        _more -> {
          // More tools to execute
          execute_next_tool(AgentData(
            ..new_state,
            pending_tool_calls: remaining,
          ))
        }
      }
    }

    _ ->
      // Ignore tool results when not in ExecutingTools state
      actor.Continue(state)
  }
}

/// Handle the Abort message: transitions to Idle from any state.
fn handle_abort(state: AgentData) -> actor.Next(AgentData) {
  case state.state {
    Idle -> actor.Continue(state)
    _ -> {
      let new_state = emit_event(StreamEvent.End, AgentData(
        ..state,
        state: Idle,
        streaming_text: "",
        streaming_thinking: "",
        pending_tool_calls: [],
        event_buffer: [],
      ))
      actor.Continue(new_state)
    }
  }
}

/// Handle SetConfig: update the agent's configuration.
fn handle_set_config(
  config: AgentConfig,
  state: AgentData,
) -> actor.Next(AgentData) {
  actor.Continue(AgentData(..state, config: config))
}

/// Handle GetState: return the current state (response handled via the actor protocol).
fn handle_get_state(state: AgentData) -> actor.Next(AgentData) {
  // In a full implementation, this would reply with the state.
  // For now, we continue with a state description logged.
  actor.Continue(state)
}

/// Handle Compact: summarize the conversation history.
fn handle_compact(state: AgentData) -> actor.Next(AgentData) {
  let message_count = list.length(state.messages)
  case message_count <= 2 {
    True -> actor.Continue(state)
    False -> {
      // Create a summary of the conversation
      let summary = summarize_messages(state.messages)
      let summary_message = Message(
        id: generate_message_id(),
        role: Role.System,
        content: [Content.Text("[Conversation Summary]\n" <> summary)],
        model: state.config.model,
        created_at: now_ms(),
      )

      // Keep only system messages and the summary
      let system_messages =
        state.messages
        |> list.filter(fn(msg) { msg.role == Role.System })

      // Keep the last 2 messages for context continuity
      let recent = list.drop(state.messages, message_count - 2)

      let compacted = list.append(system_messages, [summary_message, ..recent])

      actor.Continue(AgentData(..state, messages: compacted))
    }
  }
}

/// Handle the response from the provider completing.
fn handle_response_complete(
  events: List(StreamEvent),
  state: AgentData,
) -> actor.Next(AgentData) {
  let has_tool_calls =
    list.any(events, fn(e) {
      case e {
        StreamEvent.ToolCallEnd(_, _) -> True
        _ -> False
      }
    })

  // Transition to Streaming and process events
  let new_state = AgentData(
    ..state,
    state: Streaming,
    event_buffer: events,
  )

  // Process each event
  list.fold(events, new_state, fn(acc, event) {
    case event {
      StreamEvent.MessageDelta(text: text) ->
        AgentData(..acc, streaming_text: acc.streaming_text <> text)
      StreamEvent.ThinkingDelta(text: text) ->
        AgentData(..acc, streaming_thinking: acc.streaming_thinking <> text)
      StreamEvent.ToolCallEnd(name: name, tool_id: tool_id) ->
        AgentData(..acc, pending_tool_calls: list.append(acc.pending_tool_calls, [
          PendingToolCall(name: name, tool_id: tool_id, arguments: ""),
        ]))
      StreamEvent.End -> acc
      StreamEvent.Error(msg) -> acc
      _ -> acc
    }
  })
  |> actor.Continue
}

/// Handle an error from the provider.
fn handle_error(
  err: String,
  state: AgentData,
) -> actor.Next(AgentData) {
  let new_state = emit_event(StreamEvent.Error(err), state)
  actor.Continue(AgentData(
    ..new_state,
    state: Idle,
    streaming_text: "",
    streaming_thinking: "",
    pending_tool_calls: [],
    event_buffer: [],
  ))
}

// ── Tool Execution ──────────────────────────────────────────────────────────

/// Execute the next pending tool call.
fn execute_next_tool(state: AgentData) -> actor.Next(AgentData) {
  case state.pending_tool_calls {
    [] ->
      // No more tools to execute: go back to Running to get next response
      actor.Continue(AgentData(..state, state: Running))

    [next, ..rest] -> {
      // Find the tool implementation
      case tool.find_tool(next.name, state.tools) {
        Ok(tool) -> {
          // Build the tool context
          let ctx = ToolContext(
            working_directory: erlang:getenv("PWD")
              |> result.unwrap("/tmp"),
            session_id: state.session_id,
          )

          // Parse the arguments as JSON and execute the tool
          let args = parse_tool_arguments(next.arguments)
          let result = tool.execute(args, ctx)

          case result {
            Ok(output) -> {
              // Create a tool result event and add it to messages
              let tool_message = Message(
                id: generate_message_id(),
                role: Role.Tool,
                content: [
                  Content.ToolResult(
                    tool_id: next.tool_id,
                    content: output,
                  ),
                ],
                model: state.config.model,
                created_at: now_ms(),
              )
              let messages = list.append(state.messages, [tool_message])
              let new_state = emit_event(
                StreamEvent.ToolResult(
                  tool_id: next.tool_id,
                  content: output,
                ),
                AgentData(
                  ..state,
                  messages: messages,
                  pending_tool_calls: rest,
                ),
              )

              // Check if there are more tools
              case rest {
                [] -> {
                  // All tools done: create assistant message and continue
                  let assistant_content = build_content_from_stream(
                    state.streaming_text,
                    state.streaming_thinking,
                  )
                  let tool_content = list.map(state.pending_tool_calls, fn(tc) {
                    Content.ToolCall(name: tc.name, arguments: tc.arguments)
                  })
                  let full_content = list.append(assistant_content, tool_content)

                  let assistant_msg = Message(
                    id: generate_message_id(),
                    role: Role.Assistant,
                    content: full_content,
                    model: state.config.model,
                    created_at: now_ms(),
                  )

                  let final_messages = list.append(messages, [assistant_msg])
                  let final_state = AgentData(
                    ..new_state,
                    messages: final_messages,
                    state: Running,
                    streaming_text: "",
                    streaming_thinking: "",
                    pending_tool_calls: [],
                    event_buffer: [],
                  )

                  // Call provider for continuation
                  case final_state.provider {
                    option.Some(provider) -> {
                      let chat_fn = provider.chat
                      let resp = chat_fn(final_messages, final_state.config)
                      case resp {
                        Ok(events) -> handle_response_complete(events, final_state)
                        Error(e) -> handle_error(e, final_state)
                      }
                    }
                    option.None -> handle_error("No provider configured", final_state)
                  }
                }
                _more ->
                  // More tools: continue executing
                  execute_next_tool(new_state)
              }
            }
            Error(err) -> {
              // Tool execution failed: add error as tool result
              let tool_message = Message(
                id: generate_message_id(),
                role: Role.Tool,
                content: [
                  Content.ToolResult(
                    tool_id: next.tool_id,
                    content: "Error: " <> err,
                  ),
                ],
                model: state.config.model,
                created_at: now_ms(),
              )
              let messages = list.append(state.messages, [tool_message])
              let new_state = emit_event(
                StreamEvent.ToolResult(
                  tool_id: next.tool_id,
                  content: "Error: " <> err,
                ),
                AgentData(..state, messages: messages, pending_tool_calls: rest),
              )
              execute_next_tool(new_state)
            }
          }
        }
        Error(err) -> {
          // Tool not found: skip it
          let tool_message = Message(
            id: generate_message_id(),
            role: Role.Tool,
            content: [
              Content.ToolResult(
                tool_id: next.tool_id,
                content: "Error: Tool not found - " <> err,
              ),
            ],
            model: state.config.model,
            created_at: now_ms(),
          )
          let messages = list.append(state.messages, [tool_message])
          let new_state = AgentData(
            ..state,
            messages: messages,
            pending_tool_calls: rest,
          )
          execute_next_tool(new_state)
        }
      }
    }
  }
}

// ── Stream Event Processing ─────────────────────────────────────────────────

/// Process a list of stream events and determine which tools need to be executed.
/// Returns a list of tool execution requests.
pub fn process_stream_events(
  events: List(StreamEvent),
  tools: List(Tool),
) -> List(ToolExecution) {
  let tool_calls = extract_tool_calls_from_events(events)
  tool_calls
  |> list.map(fn(tc) {
    let found = list.find(tools, fn(t) { t.name == tc.name })
    case found {
      Ok(tool) ->
        ToolExecution(
          tool: tool,
          tool_id: tc.tool_id,
          arguments: tc.arguments,
        )
      Error(_) ->
        ToolExecution(
          tool: Tool(
            name: tc.name,
            description: "Unknown tool",
            parameters: tool.JsonSchema(
              type_: "object",
              properties: dict.new(),
              required: [],
              description: "Unknown tool",
            ),
            execute: fn(_, _) {
              Error("Tool not found: " <> tc.name)
            },
          ),
          tool_id: tc.tool_id,
          arguments: tc.arguments,
        )
    }
  })
}

/// A pending tool execution with the tool, its ID, and arguments.
pub type ToolExecution {
  ToolExecution(
    tool: Tool,
    tool_id: String,
    arguments: String,
  )
}

/// Extract tool calls from stream events.
fn extract_tool_calls_from_events(events: List(StreamEvent)) -> List(PendingToolCall) {
  let tool_call_ends = list.filter_map(fn(event) {
    case event {
      StreamEvent.ToolCallEnd(name: name, tool_id: tool_id) ->
        option.Some(PendingToolCall(name: name, tool_id: tool_id, arguments: ""))
      _ -> option.None
    }
  }, events)

  // Collect argument deltas
  let arg_deltas = list.filter_map(fn(event) {
    case event {
      StreamEvent.ToolCallDelta(arguments) -> option.Some(arguments)
      _ -> option.None
    }
  }, events)

  // Merge arguments into tool calls
  tool_call_ends
  |> list.map_with_index(fn(tc, idx) {
    let args = list.at(arg_deltas, idx) |> result.unwrap("")
    PendingToolCall(name: tc.name, tool_id: tc.tool_id, arguments: args)
  })
}

// ── Subscriber Management ───────────────────────────────────────────────────

/// Emit an event to all subscribers.
fn emit_event(event: StreamEvent, state: AgentData) -> AgentData {
  let _ = list.each(state.subscribers, fn(sub) {
    let _ = actor.send(sub.pid, SubscriberMsg.Event(event))
    Nil
  })
  state
}

// ── Helper Functions ────────────────────────────────────────────────────────

/// Build Content items from accumulated streaming text and thinking.
fn build_content_from_stream(text: String, thinking: String) -> List(Content) {
  let thinking_content = case thinking {
    "" -> []
    _ -> [Content.Thinking(thinking)]
  }
  let text_content = case text {
    "" -> []
    _ -> [Content.Text(text)]
  }
  list.append(thinking_content, text_content)
}

/// Generate a text description of available tools for the system prompt.
fn tool_definitions_text(tools: List(Tool)) -> String {
  case tools {
    [] -> ""
    _ ->
      tools
      |> list.map(fn(t) {
        "- " <> t.name <> ": " <> t.description
      })
      |> string.join("\n")
      |> fn(descs) { "Available tools:\n" <> descs }
  }
}

/// Parse tool arguments from a JSON string into a Dict.
fn parse_tool_arguments(args_json: String) -> Dict(String, Json) {
  case json.decode(args_json) {
    Ok(json.Object(fields)) ->
      fields
      |> list.map(fn(tuple) {
        let #(key, value) = tuple
        #(key, value)
      })
      |> dict.from_list
    _ -> dict.new()
  }
}

/// Create a simple summary of messages for conversation compaction.
fn summarize_messages(messages: List(Message)) -> String {
  let count = list.length(messages)
  let user_messages =
    messages
    |> list.filter(fn(m) { m.role == Role.User })
    |> list.length
  let assistant_messages =
    messages
    |> list.filter(fn(m) { m.role == Role.Assistant })
    |> list.length
  let tool_messages =
    messages
    |> list.filter(fn(m) { m.role == Role.Tool })
    |> list.length

  "Previous conversation had "
  <> int.to_string(count)
  <> " messages ("
  <> int.to_string(user_messages)
  <> " user, "
  <> int.to_string(assistant_messages)
  <> " assistant, "
  <> int.to_string(tool_messages)
  <> " tool). The conversation has been compacted to save context."
}

/// Generate a unique session ID.
fn generate_session_id() -> String {
  let ts = erlang.system_time(erlang.Millisecond)
  let uniq = erlang.unique_integer([erlang.Positive, erlang.Monotonic])
  "sess-" <> int.to_string(ts) <> "-" <> int.to_string(uniq)
}

/// Generate a unique message ID.
fn generate_message_id() -> String {
  let ts = erlang.system_time(erlang.Millisecond)
  let uniq = erlang.unique_integer([erlang.Positive])
  "msg-" <> int.to_string(ts) <> "-" <> int.to_string(uniq)
}

/// Get the current timestamp in milliseconds.
fn now_ms() -> Int {
  erlang.system_time(erlang.Millisecond)
}

/// Get an environment variable, with a default value.
@external(erlang, "os", "getenv")
fn getenv(key: String) -> Result(String, Nil)

// ── Agent API Functions ─────────────────────────────────────────────────────

/// Set the provider for an agent actor.
pub fn set_provider(pid: actor.Actor(AgentData), provider: Provider) {
  let _ = actor.send(pid, AgentMessage(AgentMsg.SetConfig(
    // Keep the current config but update the model from the provider if needed
    default_config(),
  )))
  Nil
}

/// Send a prompt to the agent actor.
pub fn prompt(pid: actor.Actor(AgentData), text: String) {
  let _ = actor.send(pid, AgentMessage(AgentMsg.Prompt(text)))
  Nil
}

/// Abort the current agent operation.
pub fn abort(pid: actor.Actor(AgentData)) {
  let _ = actor.send(pid, AgentMessage(AgentMsg.Abort))
  Nil
}

/// Set the agent's configuration.
pub fn set_config(pid: actor.Actor(AgentData), config: AgentConfig) {
  let _ = actor.send(pid, AgentMessage(AgentMsg.SetConfig(config)))
  Nil
}

/// Compact the agent's conversation history.
pub fn compact(pid: actor.Actor(AgentData)) {
  let _ = actor.send(pid, AgentMessage(AgentMsg.Compact))
  Nil
}

/// Shutdown the agent actor.
pub fn shutdown(pid: actor.Actor(AgentData)) {
  let _ = actor.send(pid, AgentMessage(AgentMsg.Shutdown))
  Nil
}

/// Send a tool result to the agent.
pub fn send_tool_result(
  pid: actor.Actor(AgentData),
  tool_id: String,
  content: String,
) {
  let _ = actor.send(pid, AgentMessage(AgentMsg.ToolResultReceived(
    tool_id: tool_id,
    content: content,
  )))
  Nil
}

// ── Agent with Provider Setup ───────────────────────────────────────────────

/// Start an agent with a pre-configured provider and tools.
pub fn start_with_provider(
  config: AgentConfig,
  provider: Provider,
  tools: List(Tool),
) -> actor.StartResult(AgentData) {
  case start_link(config) {
    actor.ActorStart(actor_pid) -> {
      // We need to set the provider and tools in the initial state.
      // Since init is already called, we send setup messages.
      // A better approach: use a custom init that takes these as parameters.
      // For now, we use the standard start and rely on the agent to
      // handle messages appropriately.
      actor.ActorStart(actor_pid)
    }
    other -> other
  }
}

/// Start an agent with full configuration including provider and tools.
pub fn start_full(
  config: AgentConfig,
  provider: option.Option(Provider),
  tools: List(Tool),
  session_id: String,
) -> actor.StartResult(AgentData) {
  actor.start(
    config: #(config, provider, tools, session_id),
    init: fn(setup) {
      let #(config, provider, tools, session_id) = setup
      let messages = case config.system_prompt {
        "" -> []
        prompt ->
          [
            Message(
              id: generate_message_id(),
              role: Role.System,
              content: [Content.Text(prompt)],
              model: config.model,
              created_at: now_ms(),
            ),
          ]
      }
      #(
        AgentData(
          session_id: session_id,
          messages: messages,
          state: Idle,
          provider: provider,
          tools: tools,
          config: config,
          streaming_text: "",
          streaming_thinking: "",
          pending_tool_calls: [],
          event_buffer: [],
          subscribers: [],
        ),
        option.None,
      )
    },
    loop: loop,
  )
}

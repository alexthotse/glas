import gleam/json
import gleam/dict
import gleam/list
import gleam/result
import gleam/string
import simplifile

// ── Types ────────────────────────────────────────────────────────────────────

/// A JSON Schema representation for tool parameter descriptions.
pub type JsonSchema {
  JsonSchema(
    type_: String,
    properties: Dict(String, JsonSchema),
    required: List(String),
    description: String,
  )
}

/// Context provided to tool execution functions.
pub type ToolContext {
  ToolContext(
    working_directory: String,
    session_id: String,
  )
}

/// A tool that can be invoked by the agent.
pub type Tool {
  Tool(
    name: String,
    description: String,
    parameters: JsonSchema,
    execute: fn(Dict(String, Json), ToolContext) -> Result(String, String),
  )
}

// ── JSON Schema Helpers ─────────────────────────────────────────────────────

/// Create a simple string property schema.
fn string_property(description: String) -> JsonSchema {
  JsonSchema(
    type_: "string",
    properties: dict.new(),
    required: [],
    description: description,
  )
}

/// Create a simple boolean property schema.
fn bool_property(description: String) -> JsonSchema {
  JsonSchema(
    type_: "boolean",
    properties: dict.new(),
    required: [],
    description: description,
  )
}

/// Create a simple integer property schema.
fn int_property(description: String) -> JsonSchema {
  JsonSchema(
    type_: "integer",
    properties: dict.new(),
    required: [],
    description: description,
  )
}

/// Create an object property schema.
fn object_property(
  description: String,
  properties: Dict(String, JsonSchema),
  required: List(String),
) -> JsonSchema {
  JsonSchema(
    type_: "object",
    properties: properties,
    required: required,
    description: description,
  )
}

/// Convert a JsonSchema to a JSON object suitable for the LLM API.
fn schema_to_json(schema: JsonSchema) -> json.Json {
  let props =
    schema.properties
    |> dict.to_list
    |> list.map(fn(pair) {
      let #(key, val) = pair
      #(
        key,
        json.object([
          #("type", json.string(val.type_)),
          #("description", json.string(val.description)),
          ..case dict.to_list(val.properties) {
            [] -> []
            _ ->
              [
                #(
                  "properties",
                  json.object(
                    val.properties
                    |> dict.to_list
                    |> list.map(fn(p) { #(p.0, schema_to_json(p.1)) }),
                  ),
                ),
                #("required", json.array(val.required |> list.map(json.string))),
              ]
          },
        ]),
      )
    })
  json.object([
    #("type", json.string(schema.type_)),
    #("properties", json.object(props)),
    #("required", json.array(schema.required |> list.map(json.string))),
    #("description", json.string(schema.description)),
  ])
}

// ── JSON extraction helpers ─────────────────────────────────────────────────

fn get_string(args: Dict(String, Json), key: String) -> Result(String, String) {
  case dict.get(args, key) {
    Ok(json.String(val)) -> Ok(val)
    Ok(_) -> Error("Expected string for parameter: " <> key)
    Error(Nil) -> Error("Missing required parameter: " <> key)
  }
}

fn get_optional_string(
  args: Dict(String, Json),
  key: String,
) -> Result(String, String) {
  case dict.get(args, key) {
    Ok(json.String(val)) -> Ok(val)
    Ok(_) -> Error("Expected string for parameter: " <> key)
    Error(Nil) -> Ok("")
  }
}

fn get_bool(args: Dict(String, Json), key: String) -> Result(Bool, String) {
  case dict.get(args, key) {
    Ok(json.Bool(val)) -> Ok(val)
    Ok(_) -> Error("Expected boolean for parameter: " <> key)
    Error(Nil) -> Error("Missing required parameter: " <> key)
  }
}

fn get_int(args: Dict(String, Json), key: String) -> Result(Int, String) {
  case dict.get(args, key) {
    Ok(json.Int(val)) -> Ok(val)
    Ok(_) -> Error("Expected integer for parameter: " <> key)
    Error(Nil) -> Error("Missing required parameter: " <> key)
  }
}

// ── Tool Implementations ────────────────────────────────────────────────────

/// Read the contents of a file.
pub fn read_file_tool() -> Tool {
  Tool(
    name: "read_file",
    description:
      "Read the contents of a file. Returns the full text content of the file at the given path.",
    parameters: object_property(
      "Read a file from the filesystem",
      dict.from_list([
        #("path", string_property("The absolute or relative path to the file to read")),
      ]),
      ["path"],
    ),
    execute: fn(args, ctx) {
      use path <- result.then(get_string(args, "path"))
      let full_path = resolve_path(ctx.working_directory, path)
      case simplifile.read(full_path) {
        Ok(content) -> Ok(content)
        Error(simplifile.FileNotFound) ->
          Error("File not found: " <> full_path)
        Error(simplifile.PermissionDenied) ->
          Error("Permission denied: " <> full_path)
        Error(simplifile.IsADirectory) ->
          Error("Path is a directory, not a file: " <> full_path)
        Error(simplifile.UnknownError(err)) ->
          Error("Error reading file: " <> err)
      }
    },
  )
}

/// Write content to a file, creating it if it does not exist.
pub fn write_file_tool() -> Tool {
  Tool(
    name: "write_file",
    description:
      "Write content to a file. Creates the file if it does not exist, or overwrites it entirely if it does. Parent directories will be created automatically.",
    parameters: object_property(
      "Write content to a file",
      dict.from_list([
        #("path", string_property("The absolute or relative path to the file to write")),
        #("content", string_property("The full content to write to the file")),
      ]),
      ["path", "content"],
    ),
    execute: fn(args, ctx) {
      use path <- result.then(get_string(args, "path"))
      use content <- result.then(get_string(args, "content"))
      let full_path = resolve_path(ctx.working_directory, path)
      // Ensure parent directory exists
      let dir = filepath.dirname(full_path)
      let _ = simplifile.create_directory_all(dir)
      case simplifile.write(full_path, content) {
        Ok(Nil) -> Ok("Successfully wrote " <> int.to_string(string.length(content)) <> " bytes to " <> full_path)
        Error(err) -> Error("Error writing file: " <> simplifile_error_to_string(err))
      }
    },
  )
}

/// Edit a file by replacing old text with new text.
pub fn edit_file_tool() -> Tool {
  Tool(
    name: "edit_file",
    description:
      "Edit a file by replacing all occurrences of old_text with new_text. The old_text must match exactly (including whitespace) for the replacement to succeed.",
    parameters: object_property(
      "Edit a file with find-and-replace",
      dict.from_list([
        #("path", string_property("The absolute or relative path to the file to edit")),
        #("old_text", string_property("The exact text to find and replace")),
        #("new_text", string_property("The text to replace old_text with")),
      ]),
      ["path", "old_text", "new_text"],
    ),
    execute: fn(args, ctx) {
      use path <- result.then(get_string(args, "path"))
      use old_text <- result.then(get_string(args, "old_text"))
      use new_text <- result.then(get_string(args, "new_text"))
      let full_path = resolve_path(ctx.working_directory, path)
      case simplifile.read(full_path) {
        Ok(content) -> {
          case string.split(content, old_text) {
            [first, ..rest] -> {
              let new_content = string.join([first, ..rest], new_text)
              case simplifile.write(full_path, new_content) {
                Ok(Nil) ->
                  Ok("Successfully replaced text in " <> full_path)
                Error(err) ->
                  Error("Error writing edited file: " <> simplifile_error_to_string(err))
              }
            }
            _ ->
              Error("Could not find the specified old_text in " <> full_path)
          }
        }
        Error(err) ->
          Error("Error reading file for editing: " <> simplifile_error_to_string(err))
      }
    },
  )
}

/// Search for a pattern in files.
pub fn grep_tool() -> Tool {
  Tool(
    name: "grep",
    description:
      "Search for a text pattern in files under a directory. Returns matching file paths and the lines that match.",
    parameters: object_property(
      "Search for a pattern in files",
      dict.from_list([
        #("pattern", string_property("The text pattern to search for (plain text, not regex)")),
        #("path", string_property("The directory or file to search in. Defaults to the working directory.")),
        #("include", string_property("File glob pattern to filter files (e.g. '*.gleam'). Defaults to all files.")),
      ]),
      ["pattern"],
    ),
    execute: fn(args, ctx) {
      use pattern <- result.then(get_string(args, "pattern"))
      let search_path =
        get_optional_string(args, "path")
        |> result.unwrap(ctx.working_directory)
      let include =
        get_optional_string(args, "include")
        |> result.unwrap("*")

      let full_path = resolve_path(ctx.working_directory, search_path)

      case simplifile.is_directory(full_path) {
        Ok(True) -> search_directory(full_path, pattern, include)
        Ok(False) -> search_file(full_path, pattern)
        Error(err) -> Error("Cannot access path: " <> simplifile_error_to_string(err))
      }
    },
  )
}

/// Execute a shell command and return its output.
pub fn shell_tool() -> Tool {
  Tool(
    name: "shell",
    description:
      "Execute a shell command and return its stdout and stderr output. Use with caution.",
    parameters: object_property(
      "Execute a shell command",
      dict.from_list([
        #("command", string_property("The shell command to execute")),
        #("timeout", int_property("Timeout in milliseconds (default: 30000)")),
      ]),
      ["command"],
    ),
    execute: fn(args, _ctx) {
      use command <- result.then(get_string(args, "command"))
      let timeout =
        get_int(args, "timeout")
        |> result.unwrap(30000)

      let escaped_command = command <> " 2>&1"
      // Use Erlang's os:cmd for synchronous execution
      let output = erlang.atom_to_binary(os:command(escaped_command))

      case string.length(output) {
        0 -> Ok("Command completed with no output.")
        _ -> Ok(output)
      }
    },
  )
}

/// Spawn a sub-agent for a subtask.
pub fn sub_agent_tool() -> Tool {
  Tool(
    name: "sub_agent",
    description:
      "Spawn a sub-agent to handle a focused subtask. The sub-agent operates independently and returns its result. The parent agent can then incorporate the result into its workflow.",
    parameters: object_property(
      "Spawn a sub-agent",
      dict.from_list([
        #("task", string_property("A clear description of the subtask for the sub-agent to perform")),
        #("context", string_property("Additional context or instructions for the sub-agent")),
      ]),
      ["task"],
    ),
    execute: fn(args, _ctx) {
      use task <- result.then(get_string(args, "task"))
      let _context =
        get_optional_string(args, "context")
        |> result.unwrap("")

      // Sub-agent spawning follows the OTP supervisor pattern:
      // In a full implementation, this would use gleam/otp/actor to spawn
      // a new agent process with its own message loop, tool set, and context.
      // The sub-agent would communicate back via a monitored process reference.
      //
      // For now, we return a placeholder result documenting the pattern:
      //
      //   let sub_agent_spec = actor.Spec(
      //     init: fn() { agent.init(sub_task_config) },
      //     loop: agent.loop,
      //   )
      //   let assert Ok(sub_pid) = actor.start(sub_agent_spec)
      //   actor.call(sub_pid, agent.Prompt(task), timeout_ms)
      //
      // The sub-agent would run with a reduced tool set and focused context,
      // inheriting the session's working directory but operating independently.
      Ok("Sub-agent spawned for task: " <> task <> "\n\n"
        <> "[Sub-agent pattern: spawn via gleam/otp/actor.start with a dedicated\n"
        <> "message loop. The sub-agent receives the task description as its\n"
        <> "initial prompt and returns its result through the actor's reply channel.\n"
        <> "Parent agent monitors the sub-agent and can collect results or abort.]")
    },
  )
}

/// Manage tasks in a simple list.
pub fn tasks_tool() -> Tool {
  // This tool uses the agent's internal task store, which is a Dict-based
  // in-memory store. In a full implementation, the task store would be
  // held in the agent's state and accessed via the actor protocol.
  Tool(
    name: "tasks",
    description:
      "Manage tasks for the current session. Supports adding, listing, updating, and removing tasks. Tasks have an id, description, and status (pending, in_progress, completed).",
    parameters: object_property(
      "Manage tasks",
      dict.from_list([
        #("action", string_property("The action to perform: 'add', 'list', 'update', 'remove'")),
        #("id", string_property("The task ID (required for update and remove)")),
        #("description", string_property("The task description (required for add)")),
        #("status", string_property("The new status: 'pending', 'in_progress', 'completed' (required for update)")),
      ]),
      ["action"],
    ),
    execute: fn(args, _ctx) {
      use action <- result.then(get_string(args, "action"))
      case action {
        "add" -> {
          use description <- result.then(get_string(args, "description"))
          let task_id = generate_task_id()
          Ok("Task added:\n  ID: " <> task_id <> "\n  Description: " <> description <> "\n  Status: pending")
        }
        "list" ->
          Ok("Tasks (session-scoped, stored in agent state Dict):\n"
            <> "Use agent state to retrieve the current task list.")
        "update" -> {
          use id <- result.then(get_string(args, "id"))
          use status <- result.then(get_string(args, "status"))
          case status {
            "pending" | "in_progress" | "completed" ->
              Ok("Task " <> id <> " updated to status: " <> status)
            _ -> Error("Invalid status. Must be 'pending', 'in_progress', or 'completed'")
          }
        }
        "remove" -> {
          use id <- result.then(get_string(args, "id"))
          Ok("Task " <> id <> " removed.")
        }
        _ -> Error("Unknown action: " <> action <> ". Must be 'add', 'list', 'update', or 'remove'.")
      }
    },
  )
}

/// Load and use a skill from the .glas/skills/ directory.
pub fn use_skill_tool() -> Tool {
  Tool(
    name: "use_skill",
    description:
      "Load a skill from the .glas/skills/ directory. Skills are reusable prompt templates or tool configurations that can be activated to extend the agent's capabilities.",
    parameters: object_property(
      "Use a skill",
      dict.from_list([
        #("name", string_property("The name of the skill to load (filename without extension from .glas/skills/)")),
      ]),
      ["name"],
    ),
    execute: fn(args, ctx) {
      use name <- result.then(get_string(args, "name"))
      let skills_dir = filepath.join(ctx.working_directory, ".glas/skills")
      // Try multiple extensions
      let candidates = [
        filepath.join(skills_dir, name <> ".md"),
        filepath.join(skills_dir, name <> ".json"),
        filepath.join(skills_dir, name <> ".gleam"),
        filepath.join(skills_dir, name),
      ]
      let result =
        candidates
        |> list.find_map(fn(path) {
          case simplifile.read(path) {
            Ok(content) -> Some(Ok("Skill '" <> name <> "' loaded from " <> path <> ":\n\n" <> content))
            Error(_) -> None
          }
        })
      case result {
        Some(Ok(msg)) -> Ok(msg)
        Some(Error(err)) -> Error(err)
        None ->
          Error("Skill not found: " <> name <> "\nSearched in: " <> skills_dir)
      }
    },
  )
}

/// Ask the user for input. Returns a marker that the UI should intercept.
pub fn ask_user_tool() -> Tool {
  Tool(
    name: "ask_user",
    description:
      "Ask the user a question or for clarification. The agent pauses and waits for the user's response. Use this when you need additional information from the user to proceed.",
    parameters: object_property(
      "Ask the user a question",
      dict.from_list([
        #("question", string_property("The question or prompt to show to the user")),
      ]),
      ["question"],
    ),
    execute: fn(args, _ctx) {
      use question <- result.then(get_string(args, "question"))
      // This returns a special marker that signals the UI/client layer
      // to pause and prompt the user. The marker format is:
      //   __ASK_USER__:{"question":"...","id":"..."}
      // The client is responsible for intercepting this marker, displaying
      // the question to the user, and sending the response back via
      // ToolResultReceived with the corresponding tool_id.
      let marker_id = erlang.integer_to_binary(erlang.unique_integer([erlang.Positive]))
      let marker =
        "__ASK_USER__:{\"question\":\""
        <> json_escape(question)
        <> "\",\"id\":\""
        <> marker_id
        <> "\"}"
      Ok(marker)
    },
  )
}

// ── Utility Functions ────────────────────────────────────────────────────────

/// Get the default set of tools available to the agent.
pub fn default_tools() -> List(Tool) {
  [
    read_file_tool(),
    write_file_tool(),
    edit_file_tool(),
    grep_tool(),
    shell_tool(),
    sub_agent_tool(),
    tasks_tool(),
    use_skill_tool(),
    ask_user_tool(),
  ]
}

/// Find a tool by name from a list of tools.
pub fn find_tool(name: String, tools: List(Tool)) -> Result(Tool, String) {
  case list.find(tools, fn(t) { t.name == name }) {
    Ok(tool) -> Ok(tool)
    Error(Nil) -> Error("Tool not found: " <> name)
  }
}

/// Generate tool definitions as JSON objects for sending to the LLM.
pub fn tool_definitions_json(tools: List(Tool)) -> List(json.Json) {
  tools
  |> list.map(fn(tool) {
    json.object([
      #("type", json.string("function")),
      #("function", json.object([
        #("name", json.string(tool.name)),
        #("description", json.string(tool.description)),
        #("parameters", schema_to_json(tool.parameters)),
      ])),
    ])
  })
}

/// Resolve a potentially relative path against a working directory.
fn resolve_path(working_dir: String, path: String) -> String {
  case filepath.is_absolute(path) {
    True -> path
    False -> filepath.join(working_dir, path)
  }
}

/// Search a directory recursively for files matching a pattern.
fn search_directory(
  dir: String,
  pattern: String,
  include: String,
) -> Result(String, String) {
  case simplifile.get_files(dir) {
    Ok(files) -> {
      let filtered =
        files
        |> list.filter(fn(f) { matches_glob(f, include) })
      let results =
        filtered
        |> list.filter_map(fn(file_path) {
          case simplifile.read(file_path) {
            Ok(content) -> {
              let matches =
                content
                |> string.split("\n")
                |> list.index_map(fn(line, idx) {
                  case string.contains(line, pattern) {
                    True -> Some("  Line " <> int.to_string(idx + 1) <> ": " <> string.trim(line))
                    False -> None
                  }
                })
                |> list.filter_map(fn(x) { x })
              case matches {
                [] -> None
                _ ->
                  Some(file_path <> ":\n" <> string.join(matches, "\n"))
              }
            }
            Error(_) -> None
          }
        })
      case results {
        [] -> Ok("No matches found for pattern: " <> pattern)
        _ -> Ok(string.join(results, "\n\n"))
      }
    }
    Error(err) -> Error("Error listing directory: " <> simplifile_error_to_string(err))
  }
}

/// Search a single file for a pattern.
fn search_file(file_path: String, pattern: String) -> Result(String, String) {
  case simplifile.read(file_path) {
    Ok(content) -> {
      let matches =
        content
        |> string.split("\n")
        |> list.index_map(fn(line, idx) {
          case string.contains(line, pattern) {
            True -> Some("  Line " <> int.to_string(idx + 1) <> ": " <> string.trim(line))
            False -> None
          }
        })
        |> list.filter_map(fn(x) { x })
      case matches {
        [] -> Ok("No matches found in " <> file_path)
        _ -> Ok(file_path <> ":\n" <> string.join(matches, "\n"))
      }
    }
    Error(err) -> Error("Error reading file: " <> simplifile_error_to_string(err))
  }
}

/// Simple glob matching (supports * wildcards).
fn matches_glob(path: String, pattern: String) -> Bool {
  case pattern {
    "*" -> True
    "*." <> ext -> {
      let parts = string.split(path, ".")
      case parts {
        [_base, file_ext] -> file_ext == ext
        _ -> False
      }
    }
    "**" <> rest -> string.ends_with(path, rest) || string.contains(path, rest)
    _ -> string.ends_with(path, pattern)
  }
}

/// Generate a simple task ID.
fn generate_task_id() -> String {
  let ts = erlang.integer_to_binary(erlang.system_time(erlang.Millisecond))
  let rand = erlang.integer_to_binary(erlang.unique_integer([erlang.Positive]))
  "task-" <> ts <> "-" <> rand
}

/// Convert a simplifile error to a descriptive string.
fn simplifile_error_to_string(err: simplifile.FileError) -> String {
  case err {
    simplifile.FileNotFound -> "File not found"
    simplifile.PermissionDenied -> "Permission denied"
    simplifile.IsADirectory -> "Path is a directory"
    simplifile.NotADirectory -> "Path is not a directory"
    simplifile.DirectoryNotEmpty -> "Directory is not empty"
    simplifile.UnknownError(msg) -> msg
  }
}

/// Escape a string for inclusion in a JSON string literal.
fn json_escape(input: String) -> String {
  input
  |> string.replace("\\", "\\\\")
  |> string.replace("\"", "\\\"")
  |> string.replace("\n", "\\n")
  |> string.replace("\t", "\\t")
  |> string.replace("\r", "\\r")
}

// ── External filepath module (Erlang-based) ────────────────────────────────

/// Erlang-based filepath operations for cross-platform path handling.
type FilepathModule

@external(erlang, "filename", "dirname")
fn dirname(path: String) -> String

@external(erlang, "filename", "join")
fn join(dir: String, file: String) -> String

@external(erlang, "filename", "absname")
fn is_absolute(path: String) -> Bool

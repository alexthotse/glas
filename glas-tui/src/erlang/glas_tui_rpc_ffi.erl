-module(glas_tui_rpc_ffi).
-export([spawn_port/1, read_port_line/1, read_port_stderr_line/1, get_port_exit_status/1, write_to_stdin/2, close_stdin/1]).

%% @doc Spawn the core agent as an OS process via Erlang port.
%% Uses line-delimited mode for stdout/stderr parsing.
%% The port is opened in binary mode with stderr_to_stdout disabled
%% so we can read stderr separately if needed.
spawn_port(Command) ->
    %% Parse the command string to extract the program and arguments
    Parts = string:tokens(Command, " "),
    [Program | Args] = Parts,
    %% Open the port with binary and line output modes
    Port = open_port({spawn_executable, Program}, [
        binary,
        {line, 4096},
        use_stdio,
        exit_status,
        {args, Args},
        stream
    ]),
    {ok, Port}.

%% @doc Read the next line from the port's stdout.
%% Blocks until a line is available or the port closes.
read_port_line(Pid) ->
    receive
        {Pid, {data, {eol, Line}}} ->
            {ok, binary_to_list(Line)};
        {Pid, {data, Line}} when is_binary(Line) ->
            {ok, string:strip(binary_to_list(Line))};
        {Pid, eof} ->
            {error, eof}
    after 5000 ->
        %% Timeout — check if port is still alive
        case erlang:port_info(Pid) of
            undefined -> {error, eof};
            _ -> read_port_line(Pid)
        end
    end.

%% @doc Read the next line from the port's stderr.
%% Note: with the current port settings stderr is merged into stdout.
%% This is a placeholder for when stderr separation is implemented.
read_port_stderr_line(Pid) ->
    receive
        {Pid, {data, {eol, Line}}} ->
            {ok, binary_to_list(Line)};
        {Pid, eof} ->
            {error, eof}
    after 5000 ->
        case erlang:port_info(Pid) of
            undefined -> {error, eof};
            _ -> read_port_stderr_line(Pid)
        end
    end.

%% @doc Get the exit status of the port.
get_port_exit_status(Pid) ->
    receive
        {Pid, {exit_status, Status}} ->
            Status
    after 1000 ->
        1
    end.

%% @doc Write data to the port's stdin.
write_to_stdin(Pid, Data) ->
    Port = case is_pid(Pid) of
        true -> Pid;
        false -> Pid  %% Pid here is actually a Port
    end,
    Port ! {self(), {command, list_to_binary(Data)}},
    ok.

%% @doc Close the port's stdin to signal no more input.
close_stdin(Pid) ->
    Port = case is_pid(Pid) of
        true -> Pid;
        false -> Pid
    end,
    Port ! {self(), close},
    ok.

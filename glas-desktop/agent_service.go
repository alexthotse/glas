package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"sync"

	"github.com/wailsapp/wails/v3/pkg/application"
)

// ---------------------------------------------------------------------------
// Data types
// ---------------------------------------------------------------------------

// SessionConfig holds the configuration passed from the frontend when
// creating a new agent session.
type SessionConfig struct {
	Model        string  `json:"model"`
	Temperature  float64 `json:"temperature"`
	MaxTokens    int     `json:"max_tokens"`
	SystemPrompt string  `json:"system_prompt"`
}

// Session represents a single conversation session with the core agent.
type Session struct {
	ID       string            `json:"id"`
	Model    string            `json:"model"`
	Messages []json.RawMessage `json:"messages"`
	Config   SessionConfig     `json:"config"`
}

// ---------------------------------------------------------------------------
// EventBus – fan-out notification channel from Go → frontend
// ---------------------------------------------------------------------------

// EventBus allows multiple listeners (typically just the Wails event system)
// to receive JSON-RPC notifications emitted by the core agent.
type EventBus struct {
	listeners []chan string
	mu        sync.RWMutex
}

// NewEventBus creates an initialised EventBus.
func NewEventBus() *EventBus {
	return &EventBus{
		listeners: make([]chan string, 0),
	}
}

// Subscribe returns a buffered channel that will receive every event emitted
// after subscription.
func (eb *EventBus) Subscribe() chan string {
	ch := make(chan string, 256)
	eb.mu.Lock()
	eb.listeners = append(eb.listeners, ch)
	eb.mu.Unlock()
	return ch
}

// Emit sends an event string to every subscriber. If a subscriber's channel
// is full the event is silently dropped so that slow consumers never block
// the producer.
func (eb *EventBus) Emit(event string) {
	eb.mu.RLock()
	defer eb.mu.RUnlock()
	for _, ch := range eb.listeners {
		select {
		case ch <- event:
		default:
			// channel full – skip to avoid blocking the producer
		}
	}
}

// Close removes all subscribers and closes their channels.
func (eb *EventBus) Close() {
	eb.mu.Lock()
	defer eb.mu.Unlock()
	for _, ch := range eb.listeners {
		close(ch)
	}
	eb.listeners = nil
}

// ---------------------------------------------------------------------------
// JSON-RPC wire types
// ---------------------------------------------------------------------------

// JsonRpcRequest represents a JSON-RPC request object.
type JsonRpcRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params"`
	ID      *int            `json:"id"`
}

// ---------------------------------------------------------------------------
// AgentService – Wails-bound service
// ---------------------------------------------------------------------------

// AgentService is the primary backend service exposed to the Lustre frontend
// via Wails bindings. It manages sessions, communicates with the glas-core
// subprocess over JSON-RPC on stdin/stdout, and fans out events to the
// frontend via the Wails event system.
type AgentService struct {
	ctx      context.Context
	app      application.App
	coreCmd  *exec.Cmd
	coreIn   io.WriteCloser
	coreOut  io.Reader
	coreErr  io.Reader
	sessions map[string]*Session
	mu       sync.RWMutex
	eventBus *EventBus
	wg       sync.WaitGroup
}

// NewAgentService creates a ready-to-use AgentService (Wails will call
// OnStartup / OnShutdown automatically).
func NewAgentService() *AgentService {
	return &AgentService{
		sessions: make(map[string]*Session),
		eventBus: NewEventBus(),
	}
}

// ---------------------------------------------------------------------------
// Wails lifecycle
// ---------------------------------------------------------------------------

// OnStartup is called by Wails once the application event-loop is ready.
func (a *AgentService) OnStartup(ctx context.Context, options application.ServiceOptions) {
	a.ctx = ctx
	a.app = options.Application
	a.startCoreAgent()
}

// OnShutdown is called by Wails when the application is about to exit.
func (a *AgentService) OnShutdown() {
	// Gracefully tell the core to end.
	if a.coreIn != nil {
		_ = a.sendRequest("session/end", nil)
		_ = a.coreIn.Close()
	}

	// Wait for reader goroutines to finish.
	a.wg.Wait()

	// Terminate the subprocess.
	if a.coreCmd != nil && a.coreCmd.Process != nil {
		_ = a.coreCmd.Process.Kill()
		_ = a.coreCmd.Wait()
	}

	// Close event subscribers.
	a.eventBus.Close()
}

// ---------------------------------------------------------------------------
// Core agent subprocess management
// ---------------------------------------------------------------------------

func (a *AgentService) startCoreAgent() {
	corePath := "glas-core" // resolved from PATH
	a.coreCmd = exec.CommandContext(a.ctx, corePath, "--server")

	var err error

	a.coreIn, err = a.coreCmd.StdinPipe()
	if err != nil {
		a.emitError("Failed to create stdin pipe: %s", err)
		return
	}

	a.coreOut, err = a.coreCmd.StdoutPipe()
	if err != nil {
		a.emitError("Failed to create stdout pipe: %s", err)
		return
	}

	a.coreErr, err = a.coreCmd.StderrPipe()
	if err != nil {
		a.emitError("Failed to create stderr pipe: %s", err)
		return
	}

	if err := a.coreCmd.Start(); err != nil {
		a.emitError("Failed to start core agent: %s", err)
		return
	}

	// Forward events to the Wails event system.
	go a.forwardEvents()

	// Reader goroutines for stdout / stderr.
	a.wg.Add(2)
	go a.readStdout()
	go a.readStderr()
}

// forwardEvents bridges the EventBus into the Wails runtime event system so
// the Lustre frontend can receive real-time notifications.
func (a *AgentService) forwardEvents() {
	ch := a.eventBus.Subscribe()
	for event := range ch {
		if a.app != nil {
			a.app.EmitEvent("agent_event", event)
		}
	}
}

func (a *AgentService) readStdout() {
	defer a.wg.Done()
	scanner := bufio.NewScanner(a.coreOut)
	// Increase the scanner buffer to handle large JSON payloads.
	scanner.Buffer(make([]byte, 0, 1024*1024), 4*1024*1024)

	for scanner.Scan() {
		line := scanner.Text()
		if line == "" {
			continue
		}

		// Attempt to parse as JSON; only forward if it looks valid.
		var raw json.RawMessage
		if err := json.Unmarshal([]byte(line), &raw); err != nil {
			continue
		}

		var req JsonRpcRequest
		if json.Unmarshal(raw, &req) == nil && req.ID == nil {
			// Notification (no request ID) → forward to frontend.
			a.eventBus.Emit(line)
		}
	}

	if err := scanner.Err(); err != nil {
		a.eventBus.Emit(fmt.Sprintf(
			`{"method":"core_log","params":{"level":"error","message":"stdout reader: %s"}}`,
			escapeJSON(err.Error()),
		))
	}
}

func (a *AgentService) readStderr() {
	defer a.wg.Done()
	scanner := bufio.NewScanner(a.coreErr)
	for scanner.Scan() {
		line := scanner.Text()
		a.eventBus.Emit(fmt.Sprintf(
			`{"method":"core_log","params":{"level":"error","message":%s}}`,
			escapeJSON(line),
		))
	}
}

// ---------------------------------------------------------------------------
// JSON-RPC helpers
// ---------------------------------------------------------------------------

// sendRequest writes a JSON-RPC request to the core agent's stdin.
func (a *AgentService) sendRequest(method string, params interface{}) error {
	a.mu.Lock()
	defer a.mu.Unlock()

	var paramsJSON json.RawMessage
	if params != nil {
		p, err := json.Marshal(params)
		if err != nil {
			return fmt.Errorf("marshal params: %w", err)
		}
		paramsJSON = p
	} else {
		paramsJSON = json.RawMessage(`{}`)
	}

	id := 1 + len(a.sessions)
	req := JsonRpcRequest{
		JSONRPC: "2.0",
		Method:  method,
		Params:  paramsJSON,
		ID:      &id,
	}

	data, err := json.Marshal(req)
	if err != nil {
		return fmt.Errorf("marshal request: %w", err)
	}

	if a.coreIn == nil {
		return fmt.Errorf("core agent not connected")
	}

	_, err = a.coreIn.Write([]byte(string(data) + "\n"))
	return err
}

func escapeJSON(s string) string {
	b, _ := json.Marshal(s)
	return string(b)
}

func (a *AgentService) emitError(format string, args ...interface{}) {
	msg := fmt.Sprintf(format, args...)
	a.eventBus.Emit(fmt.Sprintf(
		`{"method":"error","params":{"message":%s}}`,
		escapeJSON(msg),
	))
}

// ---------------------------------------------------------------------------
// Wails-bound API methods (callable from the Lustre frontend)
// ---------------------------------------------------------------------------

// StartSession creates a new agent session and returns its unique ID.
func (a *AgentService) StartSession(config SessionConfig) string {
	a.mu.Lock()
	defer a.mu.Unlock()

	sessionID := generateID()

	if config.Model == "" {
		config.Model = "gpt-4"
	}
	if config.Temperature == 0 {
		config.Temperature = 0.7
	}
	if config.MaxTokens == 0 {
		config.MaxTokens = 4096
	}
	if config.SystemPrompt == "" {
		config.SystemPrompt = "You are Glas, a helpful coding assistant."
	}

	session := &Session{
		ID:       sessionID,
		Model:    config.Model,
		Config:   config,
		Messages: make([]json.RawMessage, 0),
	}
	a.sessions[sessionID] = session

	// Tell the core agent about the new session.
	_ = a.sendRequest("session/start", map[string]interface{}{
		"session_id":   sessionID,
		"model":        config.Model,
		"temperature":  config.Temperature,
		"max_tokens":   config.MaxTokens,
		"system_prompt": config.SystemPrompt,
	})

	return sessionID
}

// SendPrompt sends a user prompt for a given session and stores the user
// message in the session history.
func (a *AgentService) SendPrompt(sessionID string, prompt string) error {
	a.mu.RLock()
	session, exists := a.sessions[sessionID]
	a.mu.RUnlock()

	if !exists {
		return fmt.Errorf("session not found: %s", sessionID)
	}

	// Persist the user message.
	userMsg, _ := json.Marshal(map[string]interface{}{
		"role":    "user",
		"content": prompt,
	})

	a.mu.Lock()
	session.Messages = append(session.Messages, userMsg)
	a.mu.Unlock()

	return a.sendRequest("agent/prompt", map[string]interface{}{
		"session_id": sessionID,
		"prompt":     prompt,
	})
}

// Abort cancels the current in-flight agent generation for a session.
func (a *AgentService) Abort(sessionID string) error {
	return a.sendRequest("agent/abort", map[string]interface{}{
		"session_id": sessionID,
	})
}

// GetState returns a JSON string describing the current state of a session.
func (a *AgentService) GetState(sessionID string) string {
	a.mu.RLock()
	session, exists := a.sessions[sessionID]
	a.mu.RUnlock()

	if !exists {
		return `{"state":"disconnected"}`
	}

	state := map[string]interface{}{
		"state":         "connected",
		"session_id":    session.ID,
		"model":         session.Model,
		"message_count": len(session.Messages),
	}
	result, _ := json.Marshal(state)
	return string(result)
}

// Compact requests that the core agent summarise the session to reduce
// context-window usage.
func (a *AgentService) Compact(sessionID string) error {
	return a.sendRequest("session/compact", map[string]interface{}{
		"session_id": sessionID,
	})
}

// SetModel switches the LLM model for an active session.
func (a *AgentService) SetModel(sessionID string, model string) error {
	a.mu.Lock()
	if session, exists := a.sessions[sessionID]; exists {
		session.Model = model
	}
	a.mu.Unlock()

	return a.sendRequest("model/set", map[string]interface{}{
		"session_id": sessionID,
		"model":      model,
	})
}

// ListSessions returns a JSON array of all active sessions.
func (a *AgentService) ListSessions() string {
	a.mu.RLock()
	defer a.mu.RUnlock()

	sessions := make([]map[string]interface{}, 0, len(a.sessions))
	for _, s := range a.sessions {
		sessions = append(sessions, map[string]interface{}{
			"id":            s.ID,
			"model":         s.Model,
			"message_count": len(s.Messages),
		})
	}

	result, _ := json.Marshal(sessions)
	return string(result)
}

// SubscribeEvents is a low-level hook for advanced use-cases. In the
// standard setup the Wails event system ("agent_event") is used instead.
func (a *AgentService) SubscribeEvents() <-chan string {
	return a.eventBus.Subscribe()
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// generateID creates a UUID-like identifier using crypto/rand.
func generateID() string {
	b := make([]byte, 16)
	if _, err := os.Open("/dev/urandom"); err == nil {
		if n, err := os.Read(b); n == 16 && err == nil {
			return fmt.Sprintf("%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:16])
		}
	}
	// Fallback: use the slice indices as a simple hash.
	return fmt.Sprintf("sess-%016x", uint64(len(b))+uint64(b[0])<<8)
}

// stripANSI removes ANSI escape sequences from a string (useful for cleaning
// core-agent stderr before forwarding to the frontend).
func stripANSI(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	inEscape := false
	for _, r := range s {
		if r == '\x1b' {
			inEscape = true
			continue
		}
		if inEscape {
			if r >= 'A' && r <= 'Z' || r == 'm' {
				inEscape = false
			}
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

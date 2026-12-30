package main

import (
	"bytes"
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/grandcat/zeroconf"
)

type config struct {
	atlasBase, atlasToken, bridgePassword, listen string
	interval                                   time.Duration
}

type safeState struct {
	UpdatedAt string         `json:"updated_at"`
	Now       int            `json:"now"`
	Seconds   float64        `json:"seconds"`
	Bans      int            `json:"bans"`
	AI        int            `json:"ai"`
	Community int            `json:"community"`
	Stages    [3]int         `json:"stages"`
	Decoys    map[string]int `json:"decoys"`
	Attacks7d int            `json:"attacks_7d"`
}

type cache struct {
	sync.RWMutex
	state              safeState
	ready              bool
	status             string
	lastSuccessfulPoll  time.Time
}

type upstreamStatusError struct{ status int }

func (e *upstreamStatusError) Error() string { return fmt.Sprintf("upstream returned HTTP %d", e.status) }

type statusResponse struct {
	Status            string `json:"status"`
	Message           string `json:"message"`
	LastSuccessfulPoll string `json:"last_successful_poll"`
}

const (
	maxResponseBytes = 1 << 20
	maxDecoyCount    = 128
	maxDecoyIDLength = 64
)

func main() {
	cfg, err := loadConfig()
	if err != nil {
		log.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	c := &cache{}
	go poll(ctx, cfg, c)

	server, err := zeroconf.Register("ATLAS//ICE//BRIDGE", "_atlas-ice-bridge._tcp", "local.", port(cfg.listen), []string{"version=0.2.0", "api=/api/v1/state"}, nil)
	if err != nil {
		log.Printf("mDNS advertisement unavailable: %v", err)
	} else {
		defer server.Shutdown()
	}

	serverHTTP := &http.Server{
		Addr:              cfg.listen,
		Handler:           newHTTPHandler(cfg, c),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       30 * time.Second,
	}
	log.Printf("ATLAS//ICE//BRIDGE listening on %s", cfg.listen)
	if err := serverHTTP.ListenAndServe(); err != nil {
		log.Fatal(err)
	}
}

func newHTTPHandler(cfg config, c *cache) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("content-type", "text/plain; charset=utf-8")
		w.Write([]byte("ok\n"))
	})
	mux.HandleFunc("GET /api/v1/status", func(w http.ResponseWriter, r *http.Request) {
		if !authorized(r, cfg.bridgePassword) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		c.RLock()
		status := c.status
		if status == "" {
			status = "checking"
		}
		lastSuccessfulPoll := ""
		if !c.lastSuccessfulPoll.IsZero() {
			lastSuccessfulPoll = c.lastSuccessfulPoll.UTC().Format(time.RFC3339)
		}
		c.RUnlock()
		w.Header().Set("content-type", "application/json")
		w.Header().Set("cache-control", "no-store")
		_ = json.NewEncoder(w).Encode(statusResponse{
			Status: status, Message: statusMessage(status), LastSuccessfulPoll: lastSuccessfulPoll,
		})
	})
	mux.HandleFunc("GET /api/v1/state", func(w http.ResponseWriter, r *http.Request) {
		if !authorized(r, cfg.bridgePassword) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		c.RLock()
		if !c.ready {
			c.RUnlock()
			http.Error(w, "upstream state unavailable", http.StatusServiceUnavailable)
			return
		}
		state := c.state
		c.RUnlock()
		w.Header().Set("content-type", "application/json")
		w.Header().Set("cache-control", "no-store")
		_ = json.NewEncoder(w).Encode(state)
	})

	return privateLANOnly(mux)
}

func loadConfig() (config, error) {
	base := strings.TrimRight(env("ATLAS_URL", "http://127.0.0.1:8090"), "/")
	listen := env("BRIDGE_LISTEN", "0.0.0.0:8091")
	interval, err := time.ParseDuration(env("POLL_INTERVAL", "15s"))
	if err != nil || interval < 5*time.Second || interval > 5*time.Minute {
		return config{}, errors.New("POLL_INTERVAL must be between 5s and 5m")
	}
	bridgePassword := os.Getenv("BRIDGE_PASSWORD")
	if _, configured := os.LookupEnv("BRIDGE_PASSWORD"); !configured {
		bridgePassword = os.Getenv("BRIDGE_TOKEN")
	}
	cfg := config{atlasBase: base, atlasToken: os.Getenv("ATLAS_READ_ONLY_TOKEN"), bridgePassword: bridgePassword, listen: listen, interval: interval}
	if len(cfg.atlasToken) < 32 {
		return config{}, errors.New("ATLAS_READ_ONLY_TOKEN must contain at least 32 characters")
	}
	if cfg.bridgePassword != "" && (len(cfg.bridgePassword) < 16 || len(cfg.bridgePassword) > 256 || strings.ContainsAny(cfg.bridgePassword, "\r\n\x00")) {
		return config{}, errors.New("BRIDGE_PASSWORD must be empty or contain 16-256 characters without line breaks")
	}
	_, portText, err := net.SplitHostPort(listen)
	if err != nil {
		return config{}, fmt.Errorf("invalid BRIDGE_LISTEN: %w", err)
	}
	listenPort, err := strconv.Atoi(portText)
	if err != nil || listenPort < 1 || listenPort > 65535 {
		return config{}, errors.New("BRIDGE_LISTEN must include a port between 1 and 65535")
	}
	u, err := url.Parse(base)
	if err != nil || u.Scheme != "http" || u.User != nil || (u.Path != "" && u.Path != "/") || u.RawPath != "" || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" {
		return config{}, errors.New("ATLAS_URL must be a plain local HTTP URL")
	}
	upstreamPort, err := strconv.Atoi(u.Port())
	if err != nil || upstreamPort < 1 || upstreamPort > 65535 {
		return config{}, errors.New("ATLAS_URL must include a port between 1 and 65535")
	}
	host := strings.ToLower(u.Hostname())
	ip := net.ParseIP(host)
	if !(ip != nil && ip.IsLoopback()) && host != "localhost" {
		return config{}, errors.New("ATLAS_URL must point to loopback on this host")
	}
	return cfg, nil
}

func poll(ctx context.Context, cfg config, c *cache) {
	client := newAPIClient()
	refreshCache(ctx, client, cfg, c)
	ticker := time.NewTicker(cfg.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			refreshCache(ctx, client, cfg, c)
		}
	}
}

func refreshCache(ctx context.Context, client *http.Client, cfg config, c *cache) {
	state, err := fetchState(ctx, client, cfg)
	if err != nil {
		log.Printf("upstream poll failed: %v", err)
		c.Lock()
		c.ready = false
		c.status = statusForError(err)
		c.Unlock()
		return
	}
	c.Lock()
	c.state, c.ready = state, true
	c.status = "connected"
	c.lastSuccessfulPoll = time.Now().UTC()
	c.Unlock()
}

func statusForError(err error) string {
	var statusErr *upstreamStatusError
	if errors.As(err, &statusErr) && statusErr.status == http.StatusUnauthorized {
		return "token_rejected"
	}
	return "unavailable"
}

func statusMessage(status string) string {
	switch status {
	case "connected":
		return "ATLAS//ICE API is reachable."
	case "token_rejected":
		return "ATLAS//ICE rejected the read-only token. Create a replacement with `sudo atlas-ice token new` and update the Bridge."
	case "checking":
		return "Waiting for the first ATLAS//ICE API poll."
	default:
		return "ATLAS//ICE is unavailable or returned invalid API data. Check the Bridge service logs."
	}
}

func newAPIClient() *http.Client {
	return &http.Client{
		Timeout: 8 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}

func fetchState(ctx context.Context, client *http.Client, cfg config) (safeState, error) {
	stateDoc, err := fetchJSON(ctx, client, cfg.atlasBase+"/api/bridge/v1/state", cfg.atlasToken)
	if err != nil {
		return safeState{}, fmt.Errorf("state: %w", err)
	}
	timelapseDoc, err := fetchJSON(ctx, client, cfg.atlasBase+"/api/bridge/v1/timelapse", cfg.atlasToken)
	if err != nil {
		return safeState{}, fmt.Errorf("timelapse: %w", err)
	}
	var state safeState
	state.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
	var ok bool
	if state.Now, ok = intValue(stateDoc["now"]); !ok {
		return safeState{}, errors.New("state response has an invalid now counter")
	}
	if state.Seconds, ok = floatValue(stateDoc["seconds"]); !ok {
		return safeState{}, errors.New("state response has an invalid seconds counter")
	}
	if state.Bans, ok = intValue(stateDoc["bans"]); !ok {
		return safeState{}, errors.New("state response has an invalid bans counter")
	}
	if state.AI, ok = intValue(stateDoc["ai"]); !ok {
		return safeState{}, errors.New("state response has an invalid ai counter")
	}
	if state.Community, ok = intValue(stateDoc["community"]); !ok {
		return safeState{}, errors.New("state response has an invalid community counter")
	}
	rawStages, ok := stateDoc["stages"].([]any)
	if !ok || len(rawStages) != len(state.Stages) {
		return safeState{}, errors.New("state response has no three-stage counter array")
	}
	for i, value := range rawStages {
		if state.Stages[i], ok = intValue(value); !ok {
			return safeState{}, fmt.Errorf("state response has an invalid stages[%d] counter", i)
		}
	}
	state.Decoys = map[string]int{}
	if raw, ok := stateDoc["decoys"].(map[string]any); ok {
		if len(raw) > maxDecoyCount {
			return safeState{}, errors.New("state response contains too many decoys")
		}
		for id, item := range raw {
			if counts, ok := item.(map[string]any); ok {
				hits, present := counts["hits"]
				if !present {
					continue
				}
				value, valid := intValue(hits)
				if !valid {
					return safeState{}, fmt.Errorf("decoy %q has an invalid hits counter", id)
				}
				if !validDecoyID(id) {
					return safeState{}, errors.New("state response contains an invalid decoy ID")
				}
				state.Decoys[id] = value
			}
		}
	} else {
		return safeState{}, errors.New("state response has no decoy counter map")
	}
	if state.Attacks7d, ok = intValue(timelapseDoc["attacks_7d"]); !ok {
		return safeState{}, errors.New("timelapse response has no valid attacks_7d counter")
	}
	return state, nil
}

func validDecoyID(id string) bool {
	if id == "" || len(id) > maxDecoyIDLength {
		return false
	}
	for _, r := range id {
		if !((r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '_' || r == '-') {
			return false
		}
	}
	return true
}

func fetchJSON(ctx context.Context, client *http.Client, url, token string) (map[string]any, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, &upstreamStatusError{status: resp.StatusCode}
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes+1))
	if err != nil {
		return nil, err
	}
	if len(body) > maxResponseBytes {
		return nil, errors.New("response exceeds 1 MiB")
	}
	var doc map[string]any
	decoder := json.NewDecoder(bytes.NewReader(body))
	decoder.UseNumber()
	if err := decoder.Decode(&doc); err != nil {
		return nil, err
	}
	if err := decoder.Decode(new(any)); !errors.Is(err, io.EOF) {
		return nil, errors.New("response contains trailing JSON data")
	}
	if doc == nil {
		return nil, errors.New("response must be a JSON object")
	}
	return doc, nil
}

func authorized(r *http.Request, password string) bool {
	if password == "" {
		return true
	}
	user, got, ok := r.BasicAuth()
	if !ok || user != "bridge" || len(got) != len(password) {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(got), []byte(password)) == 1
}

func privateLANOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host, _, err := net.SplitHostPort(r.RemoteAddr)
		ip := net.ParseIP(host)
		if err != nil || ip == nil || !(ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast()) {
			http.Error(w, "local network only", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func intValue(v any) (int, bool) {
	switch n := v.(type) {
	case json.Number:
		parsed, err := n.Int64()
		if err != nil {
			return 0, false
		}
		maxInt := int64(^uint(0) >> 1)
		if parsed < 0 || parsed > maxInt {
			return 0, false
		}
		return int(parsed), true
	case int:
		return n, n >= 0
	case float64:
		if n < 0 || n >= math.Ldexp(1, strconv.IntSize-1) || math.Trunc(n) != n || math.IsNaN(n) || math.IsInf(n, 0) {
			return 0, false
		}
		return int(n), true
	default:
		return 0, false
	}
}

func floatValue(v any) (float64, bool) {
	var f float64
	switch n := v.(type) {
	case json.Number:
		parsed, err := n.Float64()
		if err != nil {
			return 0, false
		}
		f = parsed
	case float64:
		f = n
	case int:
		f = float64(n)
	default:
		return 0, false
	}
	return f, f >= 0 && !math.IsNaN(f) && !math.IsInf(f, 0)
}
func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
func port(addr string) int { _, p, _ := net.SplitHostPort(addr); n, _ := strconv.Atoi(p); return n }


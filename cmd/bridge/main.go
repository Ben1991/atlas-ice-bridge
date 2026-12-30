package main

import (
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

type upstreamState struct {
	Now       *int           `json:"now"`
	Seconds   *float64       `json:"seconds"`
	Bans      *int           `json:"bans"`
	AI        *int           `json:"ai"`
	Community *int           `json:"community"`
	Stages    []*int         `json:"stages"`
	Decoys    map[string]any `json:"decoys"`
}

type upstreamTimelapse struct {
	Attacks7d *int `json:"attacks_7d"`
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
	var upstream upstreamState
	if err := fetchJSON(ctx, client, cfg.atlasBase+"/api/bridge/v1/state", cfg.atlasToken, &upstream); err != nil {
		return safeState{}, fmt.Errorf("state: %w", err)
	}
	var timelapse upstreamTimelapse
	if err := fetchJSON(ctx, client, cfg.atlasBase+"/api/bridge/v1/timelapse", cfg.atlasToken, &timelapse); err != nil {
		return safeState{}, fmt.Errorf("timelapse: %w", err)
	}
	if upstream.Now == nil || *upstream.Now < 0 {
		return safeState{}, errors.New("state response has an invalid now counter")
	}
	if upstream.Seconds == nil || *upstream.Seconds < 0 || math.IsNaN(*upstream.Seconds) || math.IsInf(*upstream.Seconds, 0) {
		return safeState{}, errors.New("state response has an invalid seconds counter")
	}
	if upstream.Bans == nil || *upstream.Bans < 0 {
		return safeState{}, errors.New("state response has an invalid bans counter")
	}
	if upstream.AI == nil || *upstream.AI < 0 {
		return safeState{}, errors.New("state response has an invalid ai counter")
	}
	if upstream.Community == nil || *upstream.Community < 0 {
		return safeState{}, errors.New("state response has an invalid community counter")
	}
	if len(upstream.Stages) != 3 {
		return safeState{}, errors.New("state response has no three-stage counter array")
	}
	for i, value := range upstream.Stages {
		if value == nil || *value < 0 {
			return safeState{}, fmt.Errorf("state response has an invalid stages[%d] counter", i)
		}
	}
	if upstream.Decoys == nil {
		return safeState{}, errors.New("state response has no decoy counter map")
	}
	if len(upstream.Decoys) > maxDecoyCount {
		return safeState{}, errors.New("state response contains too many decoys")
	}
	state := safeState{
		UpdatedAt: time.Now().UTC().Format(time.RFC3339),
		Now:       *upstream.Now,
		Seconds:   *upstream.Seconds,
		Bans:      *upstream.Bans,
		AI:        *upstream.AI,
		Community: *upstream.Community,
		Decoys:    make(map[string]int, len(upstream.Decoys)),
		Stages:    [3]int{*upstream.Stages[0], *upstream.Stages[1], *upstream.Stages[2]},
	}
	for id, item := range upstream.Decoys {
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
	if timelapse.Attacks7d == nil || *timelapse.Attacks7d < 0 {
		return safeState{}, errors.New("timelapse response has no valid attacks_7d counter")
	}
	state.Attacks7d = *timelapse.Attacks7d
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

func fetchJSON(ctx context.Context, client *http.Client, url, token string, target any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return &upstreamStatusError{status: resp.StatusCode}
	}
	limitedBody := &io.LimitedReader{R: resp.Body, N: maxResponseBytes + 1}
	decoder := json.NewDecoder(limitedBody)
	decoder.UseNumber()
	if err := decoder.Decode(target); err != nil {
		return err
	}
	if err := decoder.Decode(new(any)); !errors.Is(err, io.EOF) {
		return errors.New("response contains trailing JSON data")
	}
	if limitedBody.N == 0 {
		return errors.New("response exceeds 1 MiB")
	}
	return nil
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

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
func port(addr string) int { _, p, _ := net.SplitHostPort(addr); n, _ := strconv.Atoi(p); return n }



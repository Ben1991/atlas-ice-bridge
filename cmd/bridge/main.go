package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/grandcat/zeroconf"
)

type config struct {
	atlasBase, atlasToken, bridgeToken, listen string
	interval time.Duration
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
	state safeState
	ready bool
}

func main() {
	cfg, err := loadConfig()
	if err != nil {
		log.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	c := &cache{}
	go poll(ctx, cfg, c)

	server, err := zeroconf.Register("ATLAS//ICE//BRIDGE", "_atlas-ice-bridge._tcp", "local.", port(cfg.listen), nil, []string{"version=0.1.0", "api=/api/v1/state"})
	if err != nil {
		log.Printf("mDNS advertisement unavailable: %v", err)
	} else {
		defer server.Shutdown()
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("content-type", "text/plain; charset=utf-8")
		w.Write([]byte("ok\n"))
	})
	mux.HandleFunc("GET /api/v1/state", func(w http.ResponseWriter, r *http.Request) {
		if !authorized(r, cfg.bridgeToken) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		c.RLock()
		defer c.RUnlock()
		if !c.ready {
			http.Error(w, "upstream state unavailable", http.StatusServiceUnavailable)
			return
		}
		w.Header().Set("content-type", "application/json")
		w.Header().Set("cache-control", "no-store")
		_ = json.NewEncoder(w).Encode(c.state)
	})

	log.Printf("ATLAS//ICE//BRIDGE listening on %s", cfg.listen)
	if err := http.ListenAndServe(cfg.listen, privateLANOnly(mux)); err != nil {
		log.Fatal(err)
	}
}

func loadConfig() (config, error) {
	base := strings.TrimRight(env("ATLAS_URL", "http://127.0.0.1:8090"), "/")
	listen := env("BRIDGE_LISTEN", "0.0.0.0:8091")
	interval, err := time.ParseDuration(env("POLL_INTERVAL", "15s"))
	if err != nil || interval < 5*time.Second || interval > 5*time.Minute {
		return config{}, errors.New("POLL_INTERVAL must be between 5s and 5m")
	}
	cfg := config{atlasBase: base, atlasToken: os.Getenv("ATLAS_READ_ONLY_TOKEN"), bridgeToken: os.Getenv("BRIDGE_TOKEN"), listen: listen, interval: interval}
	if cfg.atlasToken == "" || cfg.bridgeToken == "" {
		return config{}, errors.New("ATLAS_READ_ONLY_TOKEN and BRIDGE_TOKEN must be set")
	}
	if _, _, err := net.SplitHostPort(listen); err != nil {
		return config{}, fmt.Errorf("invalid BRIDGE_LISTEN: %w", err)
	}
	return cfg, nil
}

func poll(ctx context.Context, cfg config, c *cache) {
	client := &http.Client{Timeout: 8 * time.Second}
	refresh := func() {
		state, err := fetchState(ctx, client, cfg)
		if err != nil {
			log.Printf("upstream poll failed: %v", err)
			return
		}
		c.Lock()
		c.state, c.ready = state, true
		c.Unlock()
	}
	refresh()
	ticker := time.NewTicker(cfg.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			refresh()
		}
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
	state.Now = integer(stateDoc["now"])
	state.Seconds = number(stateDoc["seconds"])
	state.Bans = integer(stateDoc["bans"])
	state.AI = integer(stateDoc["ai"])
	state.Community = integer(stateDoc["community"])
	if raw, ok := stateDoc["stages"].([]any); ok {
		for i := 0; i < len(raw) && i < len(state.Stages); i++ {
			state.Stages[i] = integer(raw[i])
		}
	}
	state.Decoys = map[string]int{}
	if raw, ok := stateDoc["decoys"].(map[string]any); ok {
		for id, item := range raw {
			if counts, ok := item.(map[string]any); ok {
				state.Decoys[id] = integer(counts["hits"])
			}
		}
	}
	state.Attacks7d = integer(timelapseDoc["attacks_7d"])
	return state, nil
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
		return nil, fmt.Errorf("%s returned %s", url, resp.Status)
	}
	var doc map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&doc); err != nil {
		return nil, err
	}
	return doc, nil
}

func authorized(r *http.Request, token string) bool {
	got := strings.TrimSpace(strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "))
	return len(got) == len(token) && subtle.ConstantTimeCompare([]byte(got), []byte(token)) == 1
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

func integer(v any) int { n, _ := strconv.Atoi(fmt.Sprint(v)); return n }
func number(v any) float64 { f, _ := strconv.ParseFloat(fmt.Sprint(v), 64); return f }
func env(key, fallback string) string { if v := os.Getenv(key); v != "" { return v }; return fallback }
func port(addr string) int { _, p, _ := net.SplitHostPort(addr); n, _ := strconv.Atoi(p); return n }


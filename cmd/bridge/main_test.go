package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestFetchStateUsesScopedBearerAndDropsUnapprovedFields(t *testing.T) {
	var sawState, sawTimelapse bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+"read-token-which-is-long-enough-for-tests" {
			t.Errorf("unexpected authorization header %q", r.Header.Get("Authorization"))
		}
		if user, _, ok := r.BasicAuth(); ok || user != "" {
			t.Errorf("Basic Auth must not be used by the Bridge")
		}
		w.Header().Set("content-type", "application/json")
		switch r.URL.Path {
		case "/api/bridge/v1/state":
			sawState = true
			_ = json.NewEncoder(w).Encode(map[string]any{
				"now": 4, "seconds": 31.5, "bans": 12, "ai": 2, "community": 8,
				"stages": []int{1, 2, 3},
				"decoys": map[string]any{"ssh": map[string]any{"hits": 19, "ip": "must-not-pass"}, "mazePages": 500},
				"feed":   []any{"must-not-pass"},
			})
		case "/api/bridge/v1/timelapse":
			sawTimelapse = true
			_, _ = w.Write([]byte(`{"attacks_7d":27,"events":["must-not-pass"]}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	state, err := fetchState(context.Background(), newAPIClient(), config{
		atlasBase:  server.URL,
		atlasToken: "read-token-which-is-long-enough-for-tests",
	})
	if err != nil {
		t.Fatal(err)
	}
	if !sawState || !sawTimelapse {
		t.Fatalf("expected both upstream endpoints to be polled; state=%v timelapse=%v", sawState, sawTimelapse)
	}
	if state.Now != 4 || state.Seconds != 31.5 || state.Attacks7d != 27 || state.Decoys["ssh"] != 19 {
		t.Fatalf("unexpected projected state: %+v", state)
	}
	if len(state.Decoys) != 1 {
		t.Fatalf("unapproved or non-decoy source data leaked into projection: %+v", state.Decoys)
	}
}

func TestFetchStateRejectsUnauthorizedAndMalformedUpstreamResponses(t *testing.T) {
	for name, handler := range map[string]http.HandlerFunc{
		"unauthorized":  func(w http.ResponseWriter, _ *http.Request) { http.Error(w, "no", http.StatusUnauthorized) },
		"bad json":      func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("{")) },
		"trailing json": func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte(`{"now":0} {"unexpected":true}`)) },
		"oversized body": func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(`{"now":0}` + strings.Repeat(" ", (1<<20)+1)))
		},
		"missing fields": func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(`{"now":0}`))
		},
		"null stage counter": func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(`{"now":0,"seconds":0,"bans":0,"ai":0,"community":0,"stages":[1,null,3],"decoys":{}}`))
		},
	} {
		t.Run(name, func(t *testing.T) {
			server := httptest.NewServer(handler)
			defer server.Close()
			_, err := fetchState(context.Background(), newAPIClient(), config{
				atlasBase:  server.URL,
				atlasToken: "read-token-which-is-long-enough-for-tests",
			})
			if err == nil {
				t.Fatal("expected the bad upstream response to be rejected")
			}
		})
	}
}

func TestAPIClientDoesNotFollowRedirects(t *testing.T) {
	var redirected bool
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		redirected = true
		w.WriteHeader(http.StatusOK)
	}))
	defer target.Close()
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL, http.StatusFound)
	}))
	defer source.Close()

	var payload map[string]any
	if err := fetchJSON(context.Background(), newAPIClient(), source.URL, "read-token-which-is-long-enough-for-tests", &payload); err == nil {
		t.Fatal("expected redirect response to be rejected")
	}
	if redirected {
		t.Fatal("API client followed an upstream redirect")
	}
}

func TestBridgeAuthorization(t *testing.T) {
	for _, test := range []struct {
		name     string
		username string
		password string
		want     bool
	}{
		{"valid", "bridge", "my-own-bridge-password-123", true},
		{"wrong user", "admin", "my-own-bridge-password-123", false},
		{"wrong password", "bridge", "wrong-password", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			r := httptest.NewRequest(http.MethodGet, "/api/v1/state", nil)
			if test.username != "" {
				r.SetBasicAuth(test.username, test.password)
			}
			if got := authorized(r, "my-own-bridge-password-123"); got != test.want {
				t.Fatalf("authorized() = %v, want %v", got, test.want)
			}
		})
	}
	if !authorized(httptest.NewRequest(http.MethodGet, "/api/v1/state", nil), "") {
		t.Fatal("an empty configured password must allow local API access without credentials")
	}
}

func TestPrivateLANOnly(t *testing.T) {
	h := privateLANOnly(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	for _, test := range []struct {
		remote string
		want   int
	}{
		{"127.0.0.1:1234", http.StatusNoContent},
		{"192.168.1.25:1234", http.StatusNoContent},
		{"8.8.8.8:1234", http.StatusForbidden},
		{"not-an-address", http.StatusForbidden},
	} {
		r := httptest.NewRequest(http.MethodGet, "/api/v1/state", nil)
		r.RemoteAddr = test.remote
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Errorf("remote %q got %d, want %d", test.remote, w.Code, test.want)
		}
	}
}

func TestIntValueRejectsFractionalAndNegativeValues(t *testing.T) {
	for _, value := range []any{-1, 1.5, "4", true} {
		if _, ok := intValue(value); ok {
			t.Errorf("intValue(%v) unexpectedly succeeded", value)
		}
	}
	if value, ok := intValue(json.Number("42")); !ok || value != 42 {
		t.Fatalf("intValue(JSON number) = %d, %v; want 42, true", value, ok)
	}
}

func TestIntValuePreservesLargeJSONIntegers(t *testing.T) {
	got, ok := intValue(json.Number("9007199254740993"))
	if strconv.IntSize == 64 {
		if !ok || int64(got) != 9007199254740993 {
			t.Fatalf("intValue lost integer precision: got %d, valid %v", got, ok)
		}
		return
	}
	if ok {
		t.Fatalf("intValue accepted an integer larger than this platform's int: %d", got)
	}
}

func TestValidDecoyID(t *testing.T) {
	for _, test := range []struct {
		id   string
		want bool
	}{
		{"ssh", true},
		{"web-01", true},
		{"mazePages", true},
		{"", false},
		{"bad/id", false},
		{"newline\n", false},
		{strings.Repeat("a", maxDecoyIDLength+1), false},
	} {
		if got := validDecoyID(test.id); got != test.want {
			t.Errorf("validDecoyID(%q) = %v, want %v", test.id, got, test.want)
		}
	}
}

func TestLoadConfigRejectsInvalidAddressesAndPorts(t *testing.T) {
	for name, test := range map[string]struct {
		atlasURL string
		listen   string
	}{
		"remote upstream": {atlasURL: "http://192.168.1.10:8090", listen: "0.0.0.0:8091"},
		"upstream path":   {atlasURL: "http://127.0.0.1:8090/api", listen: "0.0.0.0:8091"},
		"invalid port":    {atlasURL: "http://127.0.0.1:8090", listen: "0.0.0.0:not-a-port"},
		"zero port":       {atlasURL: "http://127.0.0.1:8090", listen: "0.0.0.0:0"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Setenv("ATLAS_URL", test.atlasURL)
			t.Setenv("BRIDGE_LISTEN", test.listen)
			t.Setenv("ATLAS_READ_ONLY_TOKEN", "read-token-which-is-long-enough-for-tests")
			t.Setenv("BRIDGE_PASSWORD", "my-own-bridge-password-123")
			if _, err := loadConfig(); err == nil {
				t.Fatal("loadConfig unexpectedly accepted an invalid address or port")
			}
		})
	}
}

func TestLoadConfigPreservesLegacyBridgeTokenWhenNoPasswordSettingExists(t *testing.T) {
	oldPassword, hadPassword := os.LookupEnv("BRIDGE_PASSWORD")
	if err := os.Unsetenv("BRIDGE_PASSWORD"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if hadPassword {
			_ = os.Setenv("BRIDGE_PASSWORD", oldPassword)
		} else {
			_ = os.Unsetenv("BRIDGE_PASSWORD")
		}
	})
	t.Setenv("ATLAS_URL", "http://127.0.0.1:8090")
	t.Setenv("BRIDGE_LISTEN", "0.0.0.0:8091")
	t.Setenv("ATLAS_READ_ONLY_TOKEN", "read-token-which-is-long-enough-for-tests")
	t.Setenv("BRIDGE_TOKEN", "legacy-bridge-token-that-is-long-enough")

	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.bridgePassword != "legacy-bridge-token-that-is-long-enough" {
		t.Fatal("legacy bridge credential was not retained as the local password")
	}

	t.Setenv("BRIDGE_PASSWORD", "")
	cfg, err = loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.bridgePassword != "" {
		t.Fatal("an explicitly empty new password setting must disable authentication")
	}
}

func TestBridgeEndToEndWithATLASAndOptionalHomeAssistantPassword(t *testing.T) {
	const atlasToken = "scoped-atlas-read-token-which-is-long-enough"
	const bridgePassword = "home-assistant-password-chosen-by-user"

	atlas := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+atlasToken {
			t.Errorf("upstream request used unexpected credentials")
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		w.Header().Set("content-type", "application/json")
		switch r.URL.Path {
		case "/api/bridge/v1/state":
			_, _ = w.Write([]byte(`{"now":4,"seconds":31.5,"bans":12,"ai":2,"community":8,"stages":[1,2,3],"decoys":{"ssh":{"hits":19},"mazePages":500},"feed":[{"ip":"203.0.113.8"}]}`))
		case "/api/bridge/v1/timelapse":
			_, _ = w.Write([]byte(`{"attacks_7d":27,"events":["private"]}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer atlas.Close()

	state, err := fetchState(context.Background(), newAPIClient(), config{atlasBase: atlas.URL, atlasToken: atlasToken})
	if err != nil {
		t.Fatal(err)
	}
	if state.Now != 4 || state.Attacks7d != 27 || state.Decoys["ssh"] != 19 || len(state.Decoys) != 1 {
		t.Fatalf("unexpected projected state: %+v", state)
	}

	for _, test := range []struct {
		name     string
		password string
		user     string
		gotPass  string
		wantCode int
	}{
		{name: "password disabled", password: "", wantCode: http.StatusOK},
		{name: "correct password", password: bridgePassword, user: "bridge", gotPass: bridgePassword, wantCode: http.StatusOK},
		{name: "wrong password", password: bridgePassword, user: "bridge", gotPass: "incorrect-password", wantCode: http.StatusUnauthorized},
		{name: "ATLAS token cannot authenticate to Bridge", password: bridgePassword, user: "bridge", gotPass: atlasToken, wantCode: http.StatusUnauthorized},
	} {
		t.Run(test.name, func(t *testing.T) {
			heartbeat := time.Now().UTC().Truncate(time.Second)
			c := &cache{state: state, ready: true, status: "connected", lastSuccessfulPoll: heartbeat}
			server := httptest.NewServer(newHTTPHandler(config{bridgePassword: test.password}, c))
			defer server.Close()
			req, err := http.NewRequest(http.MethodGet, server.URL+"/api/v1/state", nil)
			if err != nil {
				t.Fatal(err)
			}
			if test.user != "" {
				req.SetBasicAuth(test.user, test.gotPass)
			}
			resp, err := server.Client().Do(req)
			if err != nil {
				t.Fatal(err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != test.wantCode {
				t.Fatalf("GET state status = %d, want %d", resp.StatusCode, test.wantCode)
			}
			if resp.StatusCode == http.StatusOK {
				var payload map[string]any
				if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
					t.Fatal(err)
				}
				if _, found := payload["feed"]; found {
					t.Fatal("upstream private fields leaked to Home Assistant")
				}
				if payload["attacks_7d"] != float64(27) {
					t.Fatalf("unexpected Home Assistant projection: %+v", payload)
				}
				statusRequest, err := http.NewRequest(http.MethodGet, server.URL+"/api/v1/status", nil)
				if err != nil {
					t.Fatal(err)
				}
				if test.user != "" {
					statusRequest.SetBasicAuth(test.user, test.gotPass)
				}
				statusResp, err := server.Client().Do(statusRequest)
				if err != nil {
					t.Fatal(err)
				}
				defer statusResp.Body.Close()
				var status statusResponse
				if err := json.NewDecoder(statusResp.Body).Decode(&status); err != nil {
					t.Fatal(err)
				}
				if status.Status != "connected" || status.LastSuccessfulPoll != heartbeat.Format(time.RFC3339) {
					t.Fatalf("unexpected Home Assistant heartbeat status: %+v", status)
				}
			}
		})
	}
}

func TestATLASTokenRejectionProducesVisibleBridgeWarning(t *testing.T) {
	rejectToken := false
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if rejectToken {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		w.Header().Set("content-type", "application/json")
		if strings.HasSuffix(r.URL.Path, "/timelapse") {
			_, _ = w.Write([]byte(`{"attacks_7d":3}`))
			return
		}
		_, _ = w.Write([]byte(`{"now":0,"seconds":1,"bans":0,"ai":0,"community":1,"stages":[0,0,0],"decoys":{}}`))
	}))
	defer server.Close()

	cfg := config{
		atlasBase: server.URL,
		atlasToken: "scoped-atlas-read-token-which-is-long-enough",
	}
	c := &cache{}
	client := newAPIClient()
	refreshCache(context.Background(), client, cfg, c)
	c.RLock()
	firstHeartbeat := c.lastSuccessfulPoll
	c.RUnlock()
	if firstHeartbeat.IsZero() {
		t.Fatal("successful ATLAS poll did not update heartbeat")
	}
	rejectToken = true
	refreshCache(context.Background(), client, cfg, c)
	c.RLock()
	gotStatus, gotHeartbeat := c.status, c.lastSuccessfulPoll
	c.RUnlock()
	if gotStatus != "token_rejected" {
		t.Fatalf("status after rejected token = %q, want token_rejected", gotStatus)
	}
	if !gotHeartbeat.Equal(firstHeartbeat) {
		t.Fatal("failed poll changed the last successful heartbeat")
	}

	api := httptest.NewServer(newHTTPHandler(config{}, c))
	defer api.Close()
	resp, err := api.Client().Get(api.URL + "/api/v1/status")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var status statusResponse
	if err := json.NewDecoder(resp.Body).Decode(&status); err != nil {
		t.Fatal(err)
	}
	if status.Status != "token_rejected" || !strings.Contains(status.Message, "atlas-ice token new") {
		t.Fatalf("unexpected user-facing ATLAS token warning: %+v", status)
	}
	if status.LastSuccessfulPoll != firstHeartbeat.UTC().Format(time.RFC3339) {
		t.Fatalf("status endpoint lost previous heartbeat: %+v", status)
	}
}

func TestPrivateLANOnlyAllowsLinkLocal(t *testing.T) {
	h := privateLANOnly(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	r := httptest.NewRequest(http.MethodGet, "/api/v1/state", nil)
	r.RemoteAddr = "169.254.1.2:1234"
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != http.StatusNoContent {
		t.Fatalf("link-local request got %d, want %d", w.Code, http.StatusNoContent)
	}
}



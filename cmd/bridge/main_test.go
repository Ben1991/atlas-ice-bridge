package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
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

	if _, err := fetchJSON(context.Background(), newAPIClient(), source.URL, "read-token-which-is-long-enough-for-tests"); err == nil {
		t.Fatal("expected redirect response to be rejected")
	}
	if redirected {
		t.Fatal("API client followed an upstream redirect")
	}
}

func TestBridgeAuthorization(t *testing.T) {
	for _, test := range []struct {
		name   string
		header string
		want   bool
	}{
		{"valid", "Bearer a-bridge-token-that-is-long-enough", true},
		{"wrong token", "Bearer wrong", false},
		{"wrong scheme", "Basic a-bridge-token-that-is-long-enough", false},
		{"trailing whitespace", "Bearer a-bridge-token-that-is-long-enough ", false},
		{"missing", "", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			r := httptest.NewRequest(http.MethodGet, "/api/v1/state", nil)
			r.Header.Set("Authorization", test.header)
			if got := authorized(r, "a-bridge-token-that-is-long-enough"); got != test.want {
				t.Fatalf("authorized() = %v, want %v", got, test.want)
			}
		})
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
			t.Setenv("BRIDGE_TOKEN", "bridge-token-which-is-long-enough-for-tests")
			if _, err := loadConfig(); err == nil {
				t.Fatal("loadConfig unexpectedly accepted an invalid address or port")
			}
		})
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


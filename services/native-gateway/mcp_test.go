package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"
)

const testMCPHost = "jester-mcp.example.test"

type seen struct {
	mu   sync.Mutex
	reqs []*http.Request
	body []string
}

func (s *seen) last(t *testing.T) (*http.Request, string) {
	t.Helper()
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.reqs) == 0 {
		t.Fatal("upstream was not called")
	}
	return s.reqs[len(s.reqs)-1], s.body[len(s.body)-1]
}

func (s *seen) count() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.reqs)
}

func mcpSetup(t *testing.T) (http.Handler, *seen, *int) {
	t.Helper()
	calls := &seen{}
	app := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		calls.mu.Lock()
		calls.reqs = append(calls.reqs, r.Clone(r.Context()))
		calls.body = append(calls.body, string(body))
		calls.mu.Unlock()
		w.Header().Set("Set-Cookie", "leak=1")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	t.Cleanup(app.Close)
	upstream, err := url.Parse(app.URL)
	if err != nil {
		t.Fatal(err)
	}
	nativeCalls := 0
	native := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		nativeCalls++
		w.WriteHeader(http.StatusTeapot)
	})
	return withMCP(testMCPHost, upstream, native), calls, &nativeCalls
}

func TestMCPForwardsOnlyTheBearerAndTransportHeaders(t *testing.T) {
	handler, calls, _ := mcpSetup(t)
	req := httptest.NewRequest(http.MethodPost, "https://"+testMCPHost+"/mcp", strings.NewReader(`{"jsonrpc":"2.0"}`))
	req.Host = testMCPHost
	req.Header.Set("Authorization", "Bearer opaque-token")
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	req.Header.Set("Mcp-Protocol-Version", "2025-11-25")
	req.Header.Set("Mcp-Method", "tools/call")
	req.Header.Set("Mcp-Name", "jester_search_memes")
	req.Header.Set("Cookie", "_oauth2_proxy=session")
	req.Header.Set("X-Forwarded-User", "spoofed")
	req.Header.Set("X-Forwarded-Groups", "jester,jester-admin")
	req.Header.Set("X-Forwarded-Email", "spoofed@example.test")
	req.Header.Set("X-Forwarded-Preferred-Username", "spoofed")
	req.Header.Set("X-Forwarded-Host", "jester.vidur.xyz")
	req.Header.Set("X-Real-Ip", "10.0.0.1")
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status %d", w.Code)
	}
	if w.Header().Get("Set-Cookie") != "" {
		t.Error("Set-Cookie reached the client")
	}
	got, body := calls.last(t)
	if body != `{"jsonrpc":"2.0"}` || got.URL.Path != "/mcp" {
		t.Errorf("forwarded %s %q", got.URL.Path, body)
	}
	if got.Host != testMCPHost {
		t.Errorf("host %q", got.Host)
	}
	want := map[string]string{
		"Authorization":        "Bearer opaque-token",
		"Content-Type":         "application/json",
		"Accept":               "application/json, text/event-stream",
		"Mcp-Protocol-Version": "2025-11-25",
		"Mcp-Method":           "tools/call",
		"Mcp-Name":             "jester_search_memes",
	}
	for name, value := range want {
		if got.Header.Get(name) != value {
			t.Errorf("%s = %q, want %q", name, got.Header.Get(name), value)
		}
	}
	for name := range got.Header {
		lower := strings.ToLower(name)
		if lower == "cookie" || strings.HasPrefix(lower, "x-") {
			t.Errorf("forwarded %s", name)
		}
	}
}

func TestMCPMetadataIsForwardedWithoutCredentials(t *testing.T) {
	handler, calls, _ := mcpSetup(t)
	req := httptest.NewRequest(http.MethodGet, "https://"+testMCPHost+mcpMetadataPath, nil)
	req.Host = testMCPHost
	req.Header.Set("Cookie", "_oauth2_proxy=session")
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("status %d", w.Code)
	}
	got, _ := calls.last(t)
	if got.URL.Path != mcpMetadataPath || got.Header.Get("Cookie") != "" {
		t.Errorf("forwarded %s with cookie %q", got.URL.Path, got.Header.Get("Cookie"))
	}
}

func TestMCPDropsMalformedOrRepeatedAuthorization(t *testing.T) {
	handler, calls, _ := mcpSetup(t)
	for _, values := range [][]string{
		{"Basic dXNlcjpwYXNz"},
		{"Bearer"},
		{"Bearer a", "Bearer b"},
	} {
		req := httptest.NewRequest(http.MethodPost, "https://"+testMCPHost+"/mcp", strings.NewReader("{}"))
		req.Host = testMCPHost
		req.Header["Authorization"] = values
		handler.ServeHTTP(httptest.NewRecorder(), req)
		got, _ := calls.last(t)
		if got.Header.Get("Authorization") != "" {
			t.Errorf("forwarded Authorization for %v", values)
		}
	}
}

func TestMCPHostOnlyServesTheTwoPaths(t *testing.T) {
	handler, calls, native := mcpSetup(t)
	cases := []struct {
		method, target string
		status         int
	}{
		{http.MethodGet, "/", http.StatusNotFound},
		{http.MethodGet, "/api/me", http.StatusNotFound},
		{http.MethodPost, "/mcp/", http.StatusNotFound},
		{http.MethodPost, "/mcp?x=1", http.StatusNotFound},
		{http.MethodPost, "/%6dcp", http.StatusNotFound},
		{http.MethodGet, "/.well-known/oauth-protected-resource", http.StatusNotFound},
		{http.MethodGet, "/oauth2/callback", http.StatusNotFound},
		{http.MethodPut, "/mcp", http.StatusMethodNotAllowed},
		{http.MethodPost, mcpMetadataPath, http.StatusMethodNotAllowed},
	}
	for _, c := range cases {
		req := httptest.NewRequest(c.method, "https://"+testMCPHost+c.target, strings.NewReader("{}"))
		req.Host = testMCPHost
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != c.status {
			t.Errorf("%s %s: status %d, want %d", c.method, c.target, w.Code, c.status)
		}
	}
	if calls.count() != 0 {
		t.Errorf("upstream called %d times", calls.count())
	}
	if *native != 0 {
		t.Errorf("native gateway called %d times", *native)
	}
}

func TestMCPLeavesNativeHostAndHealthAlone(t *testing.T) {
	handler, calls, native := mcpSetup(t)
	for _, req := range []*http.Request{
		httptest.NewRequest(http.MethodPost, "https://"+testHost+"/mcp", strings.NewReader("{}")),
		httptest.NewRequest(http.MethodGet, "https://"+testHost+"/api/me", nil),
		httptest.NewRequest(http.MethodGet, "http://"+testMCPHost+"/healthz", nil),
	} {
		handler.ServeHTTP(httptest.NewRecorder(), req)
	}
	if *native != 3 || calls.count() != 0 {
		t.Errorf("native %d, mcp upstream %d", *native, calls.count())
	}
}

func TestMCPDisabledWithoutHost(t *testing.T) {
	native := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusTeapot)
	})
	handler := withMCP("", &url.URL{Scheme: "http", Host: "127.0.0.1:1"}, native)
	req := httptest.NewRequest(http.MethodPost, "https://"+testMCPHost+"/mcp", nil)
	req.Host = testMCPHost
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	if w.Code != http.StatusTeapot {
		t.Errorf("status %d", w.Code)
	}
}

func TestMCPBodyLimit(t *testing.T) {
	handler, _, _ := mcpSetup(t)
	req := httptest.NewRequest(http.MethodPost, "https://"+testMCPHost+"/mcp", strings.NewReader(strings.Repeat("a", mcpBodyLimit+1)))
	req.Host = testMCPHost
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	if w.Code == http.StatusOK {
		t.Error("oversized body was accepted")
	}
}
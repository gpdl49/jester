package main

import (
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	jose "github.com/go-jose/go-jose/v4"
	"github.com/go-jose/go-jose/v4/jwt"
)

const (
	testHost   = "jester-api.example.test"
	testClient = "1234567890"
	testSub    = "member-sub"
	postID     = "018bfa36-1646-7c89-8ccf-123456789abc"
	mediaPath  = "/api/memes/" + postID + "/media/thumb"
	roleClaim  = "urn:zitadel:iam:org:project:382791829931688161:roles"
)

func TestGateway(t *testing.T) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	otherKey, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	var issuerMode atomic.Value
	issuerMode.Store("")
	var userInfoCalls, jwksCalls, upstreamCalls, storageCalls atomic.Int32
	var observedMu sync.Mutex
	var observed *http.Request
	storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		storageCalls.Add(1)
		if r.Header.Get("Authorization") != "" || r.Header.Get("Cookie") != "" {
			t.Error("storage received Jester credentials")
		}
		_, _ = w.Write([]byte("fixture-image"))
	}))
	defer storage.Close()
	location := storage.URL + "/object?signature=fixture%2B1"
	idp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mode := issuerMode.Load().(string)
		switch r.URL.Path {
		case "/oauth/v2/keys":
			jwksCalls.Add(1)
			kid := "fixture"
			if mode == "rotated" {
				kid = "rotated"
			}
			_ = json.NewEncoder(w).Encode(jose.JSONWebKeySet{Keys: []jose.JSONWebKey{
				{Key: &key.PublicKey, KeyID: kid, Algorithm: "RS256", Use: "sig"},
			}})
		case "/oidc/v1/userinfo":
			userInfoCalls.Add(1)
			if !strings.HasPrefix(r.Header.Get("Authorization"), "Bearer ") {
				t.Error("UserInfo did not receive bearer credential")
			}
			switch mode {
			case "reject":
				w.WriteHeader(http.StatusUnauthorized)
				return
			case "redirect":
				http.Redirect(w, r, location, http.StatusFound)
				return
			case "unavailable":
				w.WriteHeader(http.StatusBadGateway)
				return
			case "mismatch":
				_ = json.NewEncoder(w).Encode(identity{Subject: "other-sub"})
				return
			case "unsafe profile":
				_ = json.NewEncoder(w).Encode(identity{Subject: testSub, Email: "invalid\r\nprofile", Username: "member"})
				return
			case "missing profile":
				_ = json.NewEncoder(w).Encode(identity{Subject: testSub})
				return
			}
			_ = json.NewEncoder(w).Encode(identity{Subject: testSub, Email: "member@example.test", Username: "member"})
		default:
			t.Errorf("unexpected issuer path %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer idp.Close()
	app := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upstreamCalls.Add(1)
		observedMu.Lock()
		observed = r.Clone(r.Context())
		observedMu.Unlock()
		if r.URL.Path == mediaPath {
			w.Header().Set("Location", location)
			w.Header().Set("Cache-Control", "private, max-age=300")
			w.WriteHeader(http.StatusFound)
			return
		}
		w.Header().Set("Set-Cookie", "fixture=upstream-cookie")
		w.WriteHeader(http.StatusNoContent)
	}))
	defer app.Close()
	upstream, err := url.Parse(app.URL)
	if err != nil {
		t.Fatal(err)
	}
	v := &verifier{issuer: idp.URL, clientID: testClient, client: issuerClient()}
	handler := gateway(testHost, v, upstream)

	signed := func(overrides map[string]any, signingKey *rsa.PrivateKey, kid string) string {
		t.Helper()
		now := time.Now().Unix()
		claims := map[string]any{
			"iss": idp.URL, "sub": testSub, "client_id": testClient,
			"aud": []string{testClient, audience}, "iat": now, "nbf": now, "exp": now + 60,
			roleClaim: grants(memberRole),
		}
		for claim, value := range overrides {
			claims[claim] = value
		}
		signer, err := jose.NewSigner(jose.SigningKey{Algorithm: jose.RS256, Key: jose.JSONWebKey{
			Key: signingKey, KeyID: kid,
		}}, nil)
		if err != nil {
			t.Fatal(err)
		}
		raw, err := jwt.Signed(signer).Claims(claims).Serialize()
		if err != nil {
			t.Fatal(err)
		}
		return raw
	}
	member := signed(nil, key, "fixture")
	admin := signed(map[string]any{roleClaim: grants(memberRole, adminRole, "another-role")}, key, "fixture")
	request := func(method, path, host string, auth ...string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "https://"+host+path, strings.NewReader("{}"))
		for _, value := range auth {
			req.Header.Add("Authorization", value)
		}
		for _, name := range []string{
			"Cookie", "Cookie2", "Proxy-Authorization", "X-Forwarded-User", "X_Forwarded_User",
			"X-Forwarded-Email", "X-Forwarded-Preferred-Username", "X-Forwarded-Groups", "Forwarded",
			"X-Auth-Request-User", "X-Original-URL", "X-HTTP-Method-Override",
		} {
			req.Header.Set(name, "forged")
		}
		req.Header.Set("Content-Type", "application/json")
		req.Trailer = http.Header{"Authorization": {"Bearer fixture-trailer"}}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		return w
	}

	for _, tc := range []struct {
		name string
		auth []string
		mode string
		want int
	}{
		{name: "browser cookie alone", want: 401},
		{name: "duplicated Authorization", auth: []string{"Bearer " + member, "Bearer " + member}, want: 401},
		{name: "wrong scheme", auth: []string{"Basic " + member}, want: 401},
		{name: "opaque", auth: []string{"Bearer opaque"}, want: 401},
		{name: "wrong signature", auth: []string{"Bearer " + signed(nil, otherKey, "fixture")}, want: 401},
		{name: "wrong kid", auth: []string{"Bearer " + signed(nil, key, "unknown")}, want: 401},
		{name: "wrong issuer", auth: []string{"Bearer " + signed(map[string]any{"iss": "https://other.example.test"}, key, "fixture")}, want: 401},
		{name: "missing expiry", auth: []string{"Bearer " + signed(map[string]any{"exp": nil}, key, "fixture")}, want: 401},
		{name: "expired", auth: []string{"Bearer " + signed(map[string]any{"exp": time.Now().Unix()}, key, "fixture")}, want: 401},
		{name: "not yet valid", auth: []string{"Bearer " + signed(map[string]any{"nbf": time.Now().Unix() + 60}, key, "fixture")}, want: 401},
		{name: "wrong audience", auth: []string{"Bearer " + signed(map[string]any{"aud": testClient}, key, "fixture")}, want: 401},
		{name: "browser client with project audience", auth: []string{"Bearer " + signed(map[string]any{"client_id": "fixture-web"}, key, "fixture")}, want: 401},
		{name: "wrong client", auth: []string{"Bearer " + signed(map[string]any{"client_id": "other", "azp": testClient}, key, "fixture")}, want: 401},
		{name: "missing subject", auth: []string{"Bearer " + signed(map[string]any{"sub": ""}, key, "fixture")}, want: 401},
		{name: "same-client ID token rejected by UserInfo", auth: []string{"Bearer " + signed(map[string]any{"nonce": "fixture"}, key, "fixture")}, mode: "reject", want: 401},
		{name: "revoked access token rejected by UserInfo", auth: []string{"Bearer " + member}, mode: "reject", want: 401},
		{name: "different UserInfo subject", auth: []string{"Bearer " + member}, mode: "mismatch", want: 401},
		{name: "missing UserInfo profile", auth: []string{"Bearer " + member}, mode: "missing profile", want: 503},
		{name: "unsafe UserInfo profile", auth: []string{"Bearer " + member}, mode: "unsafe profile", want: 503},
		{name: "UserInfo outage", auth: []string{"Bearer " + member}, mode: "unavailable", want: 503},
		{name: "UserInfo redirect", auth: []string{"Bearer " + member}, mode: "redirect", want: 503},
		{name: "admin alone", auth: []string{"Bearer " + signed(map[string]any{roleClaim: grants(adminRole)}, key, "fixture")}, want: 403},
		{name: "other project and flattened roles", auth: []string{"Bearer " + signed(map[string]any{
			roleClaim: nil, "urn:zitadel:iam:org:project:2:roles": grants(memberRole), "groups": []string{memberRole},
		}, key, "fixture")}, want: 403},
	} {
		t.Run(tc.name, func(t *testing.T) {
			issuerMode.Store(tc.mode)
			before := userInfoCalls.Load()
			w := request(http.MethodGet, "/api/me", testHost, tc.auth...)
			assertAPIError(t, w, tc.want)
			wantUserInfo := tc.mode != "" || tc.want == 403
			if (userInfoCalls.Load() == before+1) != wantUserInfo {
				t.Error("unexpected UserInfo call count")
			}
		})
	}
	if upstreamCalls.Load() != 0 || storageCalls.Load() != 0 || jwksCalls.Load() != 1 {
		t.Fatal("rejected requests reached the wrong server or repeatedly fetched keys")
	}

	issuerMode.Store("")
	for _, path := range []string{"/api/uploads", "/api/uploads/" + postID + "/complete"} {
		assertAPIError(t, request(http.MethodPost, path, testHost), 401)
	}
	before := userInfoCalls.Load()
	for _, tc := range []struct{ method, path string }{
		{"GET", "/api/me"}, {"GET", "/api/memes?status=approved&limit=20&cursor=abc&q=a%2Bb"},
		{"GET", "/api/posts?status=queued"}, {"POST", "/api/posts"}, {"GET", "/api/posts/" + postID},
		{"PATCH", "/api/posts/" + postID}, {"POST", "/api/posts/reorder"}, {"GET", "/api/schedule/preview?days=14"},
		{"POST", "/api/uploads"}, {"POST", "/api/uploads/" + postID + "/complete"},
	} {
		w := request(tc.method, tc.path, testHost, "Bearer "+member)
		if w.Code != 204 || w.Header().Get("Set-Cookie") != "" {
			t.Fatalf("%s %s: got %d, expected 204 without cookies", tc.method, tc.path, w.Code)
		}
		observedMu.Lock()
		got := observed
		observedMu.Unlock()
		if got.Method != tc.method || got.URL.RequestURI() != tc.path {
			t.Errorf("forwarded %s %s", got.Method, got.URL.RequestURI())
		}
		for name, value := range map[string]string{
			"X-Forwarded-User": testSub, "X-Forwarded-Email": "member@example.test",
			"X-Forwarded-Preferred-Username": "member", "X-Forwarded-Groups": memberRole,
			"Content-Type": "application/json",
		} {
			if got.Header.Get(name) != value {
				t.Errorf("unexpected upstream %s", name)
			}
		}
		for name, values := range got.Header {
			if strings.Contains(strings.Join(values, ","), "forged") || strings.Contains(strings.ToLower(name), "authorization") {
				t.Errorf("upstream received an inbound credential or identity header (%s)", name)
			}
		}
		if len(got.Trailer) != 0 {
			t.Error("forwarded request trailers")
		}
	}

	w := request("GET", mediaPath, testHost, "Bearer "+admin)
	if w.Code != 302 || w.Header().Get("Location") != location || w.Header().Get("Cache-Control") != "private, max-age=300" ||
		storageCalls.Load() != 0 || userInfoCalls.Load()-before != 11 {
		t.Fatal("did not preserve protected media redirect or verify UserInfo per request")
	}
	observedMu.Lock()
	roleHeader := observed.Header.Get("X-Forwarded-Groups")
	observedMu.Unlock()
	if roleHeader != "jester,jester-admin" {
		t.Fatal("upstream admin must have exactly the two Jester roles")
	}
	res, err := issuerClient().Get(location)
	if err != nil {
		t.Fatal(err)
	}
	_ = res.Body.Close()
	if res.StatusCode != 200 || storageCalls.Load() != 1 {
		t.Fatal("fresh storage GET failed")
	}

	before = userInfoCalls.Load()
	for _, path := range []string{
		"/", "/oauth2/callback", "/oauth2/sign_out", "/api/instagram/connect", "/api/instagram/callback",
		"/api/instagram/accounts", "/api/healthz", "/api/uploads/" + postID, "/api/me/", "/api/%6de", "/api//me",
		"/api/posts/not-a-uuid", "/api/posts/" + postID + "/publish-now",
		"/api/memes/" + postID + "/media/display", "/api/memes/" + postID + "/media/original",
	} {
		assertAPIError(t, request("GET", path, testHost, "Bearer "+admin), 404)
	}
	assertAPIError(t, request("GET", "/api/me", "jester.vidur.xyz", "Bearer "+admin), 404)
	assertAPIError(t, request("HEAD", "/api/me", testHost, "Bearer "+admin), 405)
	assertAPIError(t, request("DELETE", "/api/posts/"+postID, testHost, "Bearer "+admin), 405)
	assertAPIError(t, request("GET", "/api/posts/reorder", testHost, "Bearer "+admin), 405)
	assertAPIError(t, request("PUT", "/api/schedule/preview", testHost, "Bearer "+admin), 405)
	assertAPIError(t, request("GET", "/api/uploads", testHost, "Bearer "+admin), 405)
	assertAPIError(t, request("GET", "/api/uploads/"+postID+"/complete", testHost, "Bearer "+admin), 405)
	assertAPIError(t, request("PUT", "/api/uploads/"+postID+"/complete", testHost, "Bearer "+admin), 405)
	for _, path := range []string{"/api/uploads/" + postID, "/api/uploads/not-a-uuid/complete", "/api/uploads/" + postID + "/complete/"} {
		assertAPIError(t, request(http.MethodPost, path, testHost, "Bearer "+admin), 404)
	}
	if userInfoCalls.Load() != before || upstreamCalls.Load() != 11 {
		t.Fatal("out-of-scope request reached UserInfo or Jester")
	}

	// Make the rotation deterministic without waiting for the refresh cooldown.
	v.keys.nextRefresh = time.Time{}
	issuerMode.Store("rotated")
	if got := request("GET", "/api/me", testHost, "Bearer "+signed(nil, key, "rotated")); got.Code != 204 {
		t.Fatalf("rotated key returned %d", got.Code)
	}
	if jwksCalls.Load() != 2 {
		t.Fatal("rotated key did not trigger JWKS refresh")
	}
	assertAPIError(t, request("GET", "/api/me", testHost, "Bearer "+member), 401)
}

func grants(names ...string) map[string]map[string]string {
	result := make(map[string]map[string]string)
	for _, name := range names {
		result[name] = map[string]string{"fixture-org": "example.test"}
	}
	return result
}

func assertAPIError(t *testing.T, w *httptest.ResponseRecorder, status int) {
	t.Helper()
	if w.Code != status || w.Header().Get("Content-Type") != "application/json" {
		t.Fatalf("expected JSON %d, got %d (%s)", status, w.Code, w.Body.String())
	}
	codes := map[int]string{401: "unauthorized", 403: "forbidden", 404: "not_found", 405: "method_not_allowed", 503: "issuer_unavailable"}
	var body map[string]string
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil || body["error"] != codes[status] || body["message"] == "" {
		t.Fatalf("unexpected error response %s", w.Body.String())
	}
	if status == 401 && w.Header().Get("WWW-Authenticate") != "Bearer" {
		t.Error("401 missing Bearer challenge")
	}
	if w.Header().Get("Location") != "" || w.Header().Get("Set-Cookie") != "" || w.Header().Get("Cache-Control") != "no-store" {
		t.Error("unexpected response headers on error")
	}
}

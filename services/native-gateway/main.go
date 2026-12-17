package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"regexp"
	"slices"
	"strings"
	"time"
)

const uuid = `[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}`

var (
	postPath        = regexp.MustCompile(`^/api/posts/` + uuid + `$`)
	thumbPath       = regexp.MustCompile(`^/api/memes/` + uuid + `/media/thumb$`)
	uploadDonePath  = regexp.MustCompile(`^/api/uploads/` + uuid + `/complete$`)
	clientIDPattern = regexp.MustCompile(`^[0-9]+$`)
)

func allowedMethods(path string) []string {
	switch path {
	case "/api/me", "/api/memes", "/api/schedule/preview":
		return []string{http.MethodGet}
	case "/api/posts":
		return []string{http.MethodGet, http.MethodPost}
	case "/api/posts/reorder", "/api/uploads":
		return []string{http.MethodPost}
	}
	if postPath.MatchString(path) {
		return []string{http.MethodGet, http.MethodPatch}
	}
	if thumbPath.MatchString(path) {
		return []string{http.MethodGet}
	}
	if uploadDonePath.MatchString(path) {
		return []string{http.MethodPost}
	}
	return nil
}

type identityKey struct{}

func gateway(host string, v *verifier, upstream *url.URL) http.Handler {
	proxy := &httputil.ReverseProxy{
		Rewrite: func(p *httputil.ProxyRequest) {
			p.SetURL(upstream)
			user := p.In.Context().Value(identityKey{}).(identity)
			incoming := p.Out.Header
			// Forward only the metadata used by the native JSON API. This
			// drops all credentials and every spelling of identity headers.
			p.Out.Header = make(http.Header)
			p.Out.Trailer = nil
			for _, name := range []string{"Accept", "Content-Type"} {
				if values := incoming.Values(name); len(values) != 0 {
					p.Out.Header[name] = values
				}
			}
			p.Out.Header.Set("X-Forwarded-User", user.Subject)
			p.Out.Header.Set("X-Forwarded-Email", user.Email)
			p.Out.Header.Set("X-Forwarded-Preferred-Username", user.Username)
			p.Out.Header.Set("X-Forwarded-Groups", strings.Join(user.groups, ","))
		},
		Transport: &http.Transport{
			DialContext:           (&net.Dialer{Timeout: 2 * time.Second}).DialContext,
			ResponseHeaderTimeout: 20 * time.Second,
			IdleConnTimeout:       60 * time.Second,
			MaxIdleConnsPerHost:   10,
		},
		ModifyResponse: func(res *http.Response) error {
			res.Header.Del("Set-Cookie")
			return nil
		},
		ErrorLog: log.New(io.Discard, "", 0),
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, _ error) {
			apiError(w, http.StatusBadGateway, "upstream_unavailable", "Jester is unavailable")
		},
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Used by kubelet directly. The HTTPRoute only matches /api.
		if r.Method == http.MethodGet && r.URL.EscapedPath() == "/healthz" {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		methods := allowedMethods(r.URL.Path)
		if !strings.EqualFold(r.Host, host) || r.URL.RawPath != "" || len(methods) == 0 {
			apiError(w, http.StatusNotFound, "not_found", "Native API route not found")
			return
		}
		if !slices.Contains(methods, r.Method) {
			w.Header().Set("Allow", strings.Join(methods, ", "))
			apiError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Method not allowed")
			return
		}

		headers := r.Header.Values("Authorization")
		if len(headers) != 1 {
			unauthorized(w)
			return
		}
		scheme, raw, ok := strings.Cut(headers[0], " ")
		if !ok || !strings.EqualFold(scheme, "Bearer") || raw == "" {
			unauthorized(w)
			return
		}
		user, err := v.verify(r.Context(), raw)
		switch {
		case errors.Is(err, errInvalidToken):
			unauthorized(w)
		case err != nil:
			apiError(w, http.StatusServiceUnavailable, "issuer_unavailable", "Identity provider is unavailable")
		case !slices.Contains(user.groups, memberRole):
			apiError(w, http.StatusForbidden, "forbidden", "Requires the jester group")
		default:
			proxy.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), identityKey{}, user)))
		}
	})
}

func unauthorized(w http.ResponseWriter) {
	w.Header().Set("WWW-Authenticate", "Bearer")
	apiError(w, http.StatusUnauthorized, "unauthorized", "A valid Jester access token is required")
}

func apiError(w http.ResponseWriter, status int, code, message string) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": code, "message": message})
}

func issuerClient() *http.Client {
	return &http.Client{
		Timeout: 5 * time.Second,
		// A redirect may send the bearer credential outside the issuer.
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
		Transport: &http.Transport{
			DialContext:         (&net.Dialer{Timeout: 3 * time.Second}).DialContext,
			TLSHandshakeTimeout: 3 * time.Second,
			ForceAttemptHTTP2:   true,
			IdleConnTimeout:     60 * time.Second,
			MaxIdleConnsPerHost: 10,
		},
	}
}

func main() {
	clientID := os.Getenv("JESTER_NATIVE_CLIENT_ID")
	host := os.Getenv("JESTER_NATIVE_HOST")
	if !clientIDPattern.MatchString(clientID) || host == "" {
		log.Fatal("set JESTER_NATIVE_CLIENT_ID to the public Zitadel client ID and JESTER_NATIVE_HOST to the native API hostname")
	}
	mcpHost := os.Getenv("JESTER_MCP_HOST")
	if mcpHost != "" && (strings.EqualFold(mcpHost, host) || strings.ContainsAny(mcpHost, "/: ")) {
		log.Fatal("JESTER_MCP_HOST must be a bare hostname different from JESTER_NATIVE_HOST")
	}
	upstream := &url.URL{Scheme: "http", Host: "127.0.0.1:3000"}
	native := gateway(host, &verifier{issuer: issuer, clientID: clientID, client: issuerClient()}, upstream)
	server := &http.Server{
		Addr:                         ":4181",
		Handler:                      withMCP(mcpHost, upstream, native),
		ReadHeaderTimeout:            5 * time.Second,
		ReadTimeout:                  15 * time.Second,
		WriteTimeout:                 40 * time.Second,
		IdleTimeout:                  60 * time.Second,
		MaxHeaderBytes:               32 << 10,
		DisableGeneralOptionsHandler: true,
		ErrorLog:                     log.New(io.Discard, "", 0),
	}
	if err := server.ListenAndServe(); err != nil {
		log.Fatal("native gateway could not serve HTTP")
	}
}

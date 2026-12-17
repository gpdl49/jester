package main

import (
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
	"time"
)

// The MCP pilot (docs/mcp.md) answers on its own hostname. The gateway only
// forwards two exact paths there and does not authenticate: the app's MCP
// handler introspects the bearer itself on every request. Nothing else on the
// MCP host reaches the app, and no browser credential or identity header is
// ever forwarded on it.
const (
	mcpPath         = "/mcp"
	mcpMetadataPath = "/.well-known/oauth-protected-resource/mcp"
	mcpBodyLimit    = 1 << 20
)

// Request headers the MCP transport uses. Authorization is handled apart.
var mcpForwardHeaders = []string{
	"Accept",
	"Content-Type",
	"User-Agent",
	"Origin",
	"Mcp-Protocol-Version",
	"Mcp-Method",
	"Mcp-Name",
}

func mcpForwarder(host string, upstream *url.URL) http.Handler {
	proxy := &httputil.ReverseProxy{
		Rewrite: func(p *httputil.ProxyRequest) {
			p.SetURL(upstream)
			// The app checks the host, so the browser proxy on the main
			// hostname can never reach the MCP endpoint.
			p.Out.Host = host
			incoming := p.Out.Header
			p.Out.Header = make(http.Header)
			p.Out.Trailer = nil
			for _, name := range mcpForwardHeaders {
				if values := incoming.Values(name); len(values) != 0 {
					p.Out.Header[http.CanonicalHeaderKey(name)] = values
				}
			}
			// Only one well-formed bearer. Anything else is dropped, and the
			// app answers 401 with its resource metadata challenge.
			if auth := incoming.Values("Authorization"); len(auth) == 1 {
				scheme, raw, ok := strings.Cut(auth[0], " ")
				if ok && strings.EqualFold(scheme, "Bearer") && raw != "" {
					p.Out.Header.Set("Authorization", auth[0])
				}
			}
		},
		Transport: &http.Transport{
			DialContext:           (&net.Dialer{Timeout: 2 * time.Second}).DialContext,
			ResponseHeaderTimeout: 30 * time.Second,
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
		if r.URL.RawPath != "" || r.URL.RawQuery != "" {
			apiError(w, http.StatusNotFound, "not_found", "Not found")
			return
		}
		switch r.URL.Path {
		case mcpPath:
			switch r.Method {
			case http.MethodPost, http.MethodGet, http.MethodDelete:
			default:
				w.Header().Set("Allow", "POST, GET, DELETE")
				apiError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Method not allowed")
				return
			}
		case mcpMetadataPath:
			if r.Method != http.MethodGet {
				w.Header().Set("Allow", "GET")
				apiError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Method not allowed")
				return
			}
		default:
			apiError(w, http.StatusNotFound, "not_found", "Not found")
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, mcpBodyLimit)
		proxy.ServeHTTP(w, r)
	})
}

// withMCP sends requests for the MCP host to the forwarder and everything
// else, including kubelet's /healthz, to the native API gateway. An empty
// mcpHost leaves the native gateway exactly as it was.
func withMCP(mcpHost string, upstream *url.URL, native http.Handler) http.Handler {
	if mcpHost == "" {
		return native
	}
	forward := mcpForwarder(mcpHost, upstream)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.EqualFold(r.Host, mcpHost) && r.URL.EscapedPath() != "/healthz" {
			forward.ServeHTTP(w, r)
			return
		}
		native.ServeHTTP(w, r)
	})
}
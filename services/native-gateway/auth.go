package main

import (
	"context"
	"crypto/rsa"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	jose "github.com/go-jose/go-jose/v4"
	"github.com/go-jose/go-jose/v4/jwt"
)

const (
	issuer      = "https://z.vidur.xyz"
	audience    = "382791829931688161"
	memberRole  = "jester"
	adminRole   = "jester-admin"
	keyTTL      = 5 * time.Minute
	keyRetry    = 5 * time.Second
	issuerLimit = 1 << 20
)

var (
	errInvalidToken = errors.New("invalid access token")
	errIssuer       = errors.New("identity provider unavailable")
)

type verifier struct {
	issuer, clientID string
	client           *http.Client
	keys             keyCache
}

type keyCache struct {
	mu          sync.Mutex
	keys        map[string]*rsa.PublicKey
	expires     time.Time
	nextRefresh time.Time
	lastError   error
}

type identity struct {
	Subject  string `json:"sub"`
	Email    string `json:"email"`
	Username string `json:"preferred_username"`
	groups   []string
}

type nativeClaims struct {
	jwt.Claims
	ClientID string                       `json:"client_id"`
	Roles    map[string]map[string]string `json:"urn:zitadel:iam:org:project:382791829931688161:roles"`
}

func (v *verifier) verify(ctx context.Context, raw string) (identity, error) {
	var user identity
	token, err := jwt.ParseSigned(raw, []jose.SignatureAlgorithm{jose.RS256})
	if err != nil || len(token.Headers) != 1 || token.Headers[0].KeyID == "" {
		return user, errInvalidToken
	}

	key, err := v.signingKey(ctx, token.Headers[0].KeyID)
	if err != nil {
		return user, err
	}
	var claims nativeClaims
	if token.Claims(key, &claims) != nil || claims.Expiry == nil ||
		!headerValue(claims.Subject) || claims.ClientID != v.clientID {
		return user, errInvalidToken
	}
	now := time.Now()
	if !now.Before(claims.Expiry.Time()) || claims.ValidateWithLeeway(jwt.Expected{
		Issuer: v.issuer, AnyAudience: jwt.Audience{audience}, Time: now,
	}, 0) != nil {
		return user, errInvalidToken
	}

	status, err := v.getJSON(ctx, "/oidc/v1/userinfo", raw, &user)
	if status == http.StatusUnauthorized || status == http.StatusForbidden {
		return user, errInvalidToken
	}
	if err != nil {
		return user, errIssuer
	}
	if user.Subject != claims.Subject {
		return user, errInvalidToken
	}
	// Both fields are required to avoid overwriting the profile from a
	// previous browser session with empty proxy headers.
	if !headerValue(user.Email) || !headerValue(user.Username) {
		return user, errIssuer
	}
	for _, role := range []string{memberRole, adminRole} {
		if len(claims.Roles[role]) > 0 {
			user.groups = append(user.groups, role)
		}
	}
	return user, nil
}

func headerValue(value string) bool {
	if value == "" || value != strings.TrimSpace(value) {
		return false
	}
	for _, ch := range value {
		if ch < ' ' || ch == 127 {
			return false
		}
	}
	return true
}

func (v *verifier) signingKey(ctx context.Context, kid string) (*rsa.PublicKey, error) {
	cache := &v.keys
	cache.mu.Lock()
	defer cache.mu.Unlock()

	now := time.Now()
	key := cache.keys[kid]
	if key != nil && now.Before(cache.expires) {
		return key, nil
	}
	// Refresh on a key miss for rotation, with a shared cooldown to bound
	// issuer traffic even when requests supply arbitrary key IDs.
	if now.Before(cache.nextRefresh) {
		if cache.lastError != nil {
			return nil, cache.lastError
		}
		return nil, errInvalidToken
	}
	cache.nextRefresh = now.Add(keyRetry)
	var jwks jose.JSONWebKeySet
	if _, err := v.getJSON(ctx, "/oauth/v2/keys", "", &jwks); err != nil {
		cache.lastError = errIssuer
		return nil, errIssuer
	}
	keys := make(map[string]*rsa.PublicKey)
	for _, jwk := range jwks.Keys {
		key, ok := jwk.Key.(*rsa.PublicKey)
		if !ok || key.N.BitLen() < 2048 || jwk.KeyID == "" ||
			(jwk.Algorithm != "" && jwk.Algorithm != string(jose.RS256)) ||
			(jwk.Use != "" && jwk.Use != "sig") {
			continue
		}
		if _, duplicate := keys[jwk.KeyID]; duplicate {
			cache.lastError = errIssuer
			return nil, errIssuer
		}
		keys[jwk.KeyID] = key
	}
	if len(keys) == 0 {
		cache.lastError = errIssuer
		return nil, errIssuer
	}
	cache.keys = keys
	cache.expires = time.Now().Add(keyTTL)
	cache.lastError = nil
	if key := keys[kid]; key != nil {
		return key, nil
	}
	return nil, errInvalidToken
}

func (v *verifier) getJSON(ctx context.Context, path, bearer string, dst any) (int, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, v.issuer+path, nil)
	if err != nil {
		return 0, errIssuer
	}
	req.Header.Set("Accept", "application/json")
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	res, err := v.client.Do(req)
	if err != nil {
		return 0, errIssuer
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return res.StatusCode, errIssuer
	}
	body, err := io.ReadAll(io.LimitReader(res.Body, issuerLimit+1))
	if err != nil || len(body) > issuerLimit || json.Unmarshal(body, dst) != nil {
		return res.StatusCode, errIssuer
	}
	return res.StatusCode, nil
}

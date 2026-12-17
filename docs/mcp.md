# Jester MCP

Streamable HTTP at the canonical resource `https://jester-mcp.vidur.xyz/mcp`.
**Deployment disabled** by default (`MCP_EXPOSURE_ENABLED=false`). Wardrobe
pilots first; Jester follows the same auth and gateway pattern with its own
Zitadel project.

Codex (≥0.167) registers against the canonical resource URL with S256 PKCE and
the targeted API-audience scope (see **Auth**). Provisioning supplies ESO Secret
`jester-mcp-zitadel` in Centerpoint `jester-system` (Wardrobe **four-key**
contract).

## Transport

| Path | Methods |
|------|---------|
| `/mcp` | `POST`, `GET`, `DELETE` |
| `/.well-known/oauth-protected-resource/mcp` | `GET` (RFC 9728, path-inserted) |

The **native gateway** (`services/native-gateway/mcp.go`) opt-in via
`JESTER_MCP_HOST=jester-mcp.vidur.xyz` forwards only those two exact paths to
the app on `127.0.0.1:3000`. It does **not** validate tokens (the app
introspects). It forwards a single `Authorization: Bearer` plus MCP transport
headers (`Accept`, `Content-Type`, `User-Agent`, `Origin`,
`Mcp-Protocol-Version`, `Mcp-Method`, `Mcp-Name`), sets `Host` to the MCP
hostname, strips cookies and every `X-Forwarded-*` header, drops `Set-Cookie` on
responses, and caps bodies at 1 MiB. Anything else on the MCP host → 404.
`jester-api.vidur.xyz` and `/healthz` are unchanged.

The app answers on `/mcp` only when `Host` matches `MCP_RESOURCE_URL` and
exposure is enabled, so the browser oauth2-proxy on the main hostname cannot
reach MCP.

Legacy dev paths `/api/mcp` and `/api/.well-known/oauth-protected-resource/mcp`
remain for local testing without the gateway.

## Zitadel resources (planned)

| Crossplane name | Kind |
|-----------------|------|
| `jester-mcp` | Project (MCP token audience) |
| `jester-mcp-codex` | Oidc (public client) |
| `jester-mcp-api` | API (Basic introspection) |

Introspection uses **`jester-mcp-api`** (Basic). Codex requests
`openid offline_access urn:zitadel:iam:org:project:id:<jester-mcp-api-client-id>:aud`
so the access token carries **both** the `jester-mcp` project id and the API app
audience. Homestacks **roles** live in
`urn:zitadel:iam:org:project:<MCP_HOMESTACKS_ROLE_PROJECT_ID>:roles` on the
introspection response — **not** as the token’s only `aud`.

## Auth

See [Homestacks `docs/mcp-authorization.md`](https://github.com/gpdl49/homestacks/blob/main/docs/mcp-authorization.md).

On each MCP `POST`:

1. **Introspect** Bearer access token (`jester-mcp-api` Basic → `{issuer}/oauth/v2/introspect`).
2. Require `active`, fixed `iss`, `sub`, **`aud` contains `MCP_OIDC_AUDIENCE` + `MCP_OIDC_API_AUDIENCE`**, allowlisted public `client_id`, valid `exp`.
3. **Roles** from that namespaced claim only; each role key counts only if its
   grant map includes `MCP_HOMESTACKS_ROLE_ORG_ID` (`382757101732167899`).
   Generic `urn:zitadel:iam:org:project:roles` is ignored. No PAT, no Management
   grant search.
4. Map `sub` → `User`; enforce role; attribute draft writes.

Native oauth2-proxy and iOS JWT gateway paths are unchanged (`MCP_*` only).

### Environment (app)

| Variable | Value | Secret key (`jester-mcp-zitadel`) |
|----------|-------|-------------------------------------|
| `MCP_EXPOSURE_ENABLED` | `false` until activation | — |
| `MCP_VERIFIER_MODE` | `zitadel` in prod | — |
| `MCP_RESOURCE_URL` | `https://jester-mcp.vidur.xyz/mcp` | — |
| `MCP_OIDC_ISSUER` | `https://z.vidur.xyz` | — |
| `MCP_OIDC_AUDIENCE` | `jester-mcp` project id | `project_id` |
| `MCP_OIDC_ALLOWED_CLIENT_IDS` | Codex public client id | `oidc_client_id` |
| `MCP_OIDC_API_AUDIENCE` | API app audience (token `aud`) | `introspection_client_id` |
| `MCP_OIDC_INTROSPECTION_CLIENT_ID` | Basic introspection client | `introspection_client_id` |
| `MCP_OIDC_INTROSPECTION_CLIENT_SECRET` | API app secret | `introspection_client_secret` |
| `MCP_HOMESTACKS_ROLE_PROJECT_ID` | Homestacks role project (`382791829931688161`) | plain |
| `MCP_HOMESTACKS_ROLE_ORG_ID` | Org id under each role grant (`382757101732167899`) | plain |

Homestacks provisioning (draft [PR #1324](https://github.com/gpdl49/homestacks/pull/1324)):
ESO Secret `jester-mcp-zitadel` in `jester-system` — registration only until
Jester deployment binds env and routes.

Introspection roles use **only**
`urn:zitadel:iam:org:project:<MCP_HOMESTACKS_ROLE_PROJECT_ID>:roles`; each
accepted role must name `MCP_HOMESTACKS_ROLE_ORG_ID` in its grant map. Generic
`urn:zitadel:iam:org:project:roles` and other projects are ignored.

Native gateway: `JESTER_MCP_HOST=jester-mcp.vidur.xyz` (must differ from
`JESTER_NATIVE_HOST`).

## Tools

| Tool | Mutates? |
|------|----------|
| `jester_search_memes` | No |
| `jester_posting_calendar_preview` | No |
| `jester_create_draft` | Yes — **draft only** |

`jester_create_draft` always creates `status: draft` (no queue, schedule, or
publish). **`idempotencyKey` is required** (8–200 chars): same key + same body
returns the existing draft; different body → `422 idempotency_key_reused`.

## Rollout (after Wardrobe)

Homestacks GitOps → `jester-mcp-zitadel` → `MCP_*` env → HTTPRoute for
`jester-mcp.vidur.xyz` → `JESTER_MCP_HOST` on gateway image →
`MCP_EXPOSURE_ENABLED=true` → two-user + Codex matrix. Not merged until gates pass.
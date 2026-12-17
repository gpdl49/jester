# Jester MCP

Streamable HTTP at `/api/mcp`. **Deployment disabled** (`MCP_EXPOSURE_ENABLED=false`).
Wardrobe pilots first; Jester follows the same auth pattern with its own project.

## Zitadel resources (planned)

| Crossplane name | Kind |
|-----------------|------|
| `jester-mcp` | Project (MCP token audience) |
| `jester-mcp-codex` | Oidc (public client) |
| `jester-mcp-api` | API (Basic introspection) |

Introspection uses **`jester-mcp-api`** (Basic). Codex requests
`openid offline_access urn:zitadel:iam:org:project:id:<jester-mcp-api-client-id>:aud`
so the access token carries **both** the `jester-mcp` project id and the API app
audience. The Homestacks **role** project id is **not** on the token `aud`.

## Auth

See [Homestacks `docs/mcp-authorization.md`](https://github.com/gpdl49/homestacks/blob/main/docs/mcp-authorization.md).

On each request:

1. **Introspect** Bearer access token (`jester-mcp-api` Basic → `{issuer}/oauth/v2/introspect`).
2. Require `active`, fixed `iss`, `sub`, **`aud` contains `MCP_OIDC_AUDIENCE` + `MCP_OIDC_API_AUDIENCE`**, allowlisted public `client_id`, valid `exp`.
3. **Roles** from live introspection claim
   `urn:zitadel:iam:org:project:<MCP_HOMESTACKS_ROLE_PROJECT_ID>:roles` (`jester` /
   `jester-admin`). Grant removal shows up on the next introspection; deactivation →
   `active: false`. **No PAT**, no Management grant search.
4. Map `sub` → `User`; enforce role; attribute draft writes.

Native/oauth2-proxy paths unchanged (`MCP_*` only). Future ingress: mirror Wardrobe’s
**exact-path gateway**; do not assume oauth2-proxy skip forwards opaque Bearer until
verified.

### Environment

| Variable | Purpose |
|----------|---------|
| `MCP_EXPOSURE_ENABLED` | `false` |
| `MCP_VERIFIER_MODE` | `test` \| `zitadel` |
| `MCP_OIDC_ISSUER` | `https://z.vidur.xyz` |
| `MCP_OIDC_AUDIENCE` | `jester-mcp` project id |
| `MCP_OIDC_API_AUDIENCE` | API app aud from Zitadel scope |
| `MCP_OIDC_ALLOWED_CLIENT_IDS` | e.g. `jester-mcp-codex` |
| `MCP_OIDC_INTROSPECTION_CLIENT_ID` / `_SECRET` | `jester-mcp-api` |
| `MCP_HOMESTACKS_ROLE_PROJECT_ID` | Role claim project id (introspection only) |

RFC 9728: `GET /api/.well-known/oauth-protected-resource/mcp`.

## Tools

`jester_search_memes`, `jester_posting_calendar_preview`, `jester_create_draft`
(draft-only, `idempotencyKey` for retries).

## Rollout (after Wardrobe)

Homestacks GitOps → ESO secret → `MCP_*` env → gateway route → exposure flag →
two-user + Codex matrix. Not merged until gates pass.
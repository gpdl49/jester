# Jester MCP

Streamable HTTP endpoint at `/api/mcp` for human-attributed, read-mostly curation
helpers. Production exposure stays off (`MCP_EXPOSURE_ENABLED=false`) until
Homestacks provisions Zitadel and GitOps wiring lands (Wardrobe pilots first).

## Zitadel names (planned, @thread:thr_t62szittxu)

| Resource | Suggested Crossplane name |
|----------|---------------------------|
| MCP project | `jester-mcp` (Project) |
| Codex public client | `jester-mcp-codex` (Oidc) |
| Introspection API | `jester-mcp-api` (API) |
| Role reader | `jester-mcp-role-reader` (MachineUser / PAT) |

Native/browser auth (`oauth2-proxy`, `services/native-gateway`) is unchanged; all
MCP config is `MCP_*` only (not `lib/env.ts`).

## Auth (shared Homestacks contract)

See [Homestacks `docs/mcp-authorization.md`](https://github.com/gpdl49/homestacks/blob/main/docs/mcp-authorization.md).

- Bearer **access tokens only**; opaque introspection at `{issuer}/oauth/v2/introspect`
  with `jester-mcp-api` (Basic auth): `active`, `iss`, `sub`, `aud`, `client_id`, `exp`.
- Require **issuer** `https://z.vidur.xyz`, non-empty **sub**, the **`jester-mcp` project
  audience**, and an allowlisted MCP client id (`jester-mcp-codex`, …) — both checks mandatory.
- **Per-human roles**: enforce **`jester` / `jester-admin` from live introspection**
  (`urn:zitadel:iam:org:project:<homestacks-project-id>:roles` or explicit MCP
  grants on the token). Management grant search + project-viewer PAT is **not**
  used (auth proof: unrelated same-org grants). `MCP_ROLE_READER_ENABLED` stays
  `false`; legacy grant-search seam is test-only.

### Environment (MCP-only)

| Variable | Purpose |
|----------|---------|
| `MCP_EXPOSURE_ENABLED` | Gate (`false` default) |
| `MCP_VERIFIER_MODE` | `test` or `zitadel` |
| `MCP_OIDC_ISSUER` | `https://z.vidur.xyz` |
| `MCP_OIDC_AUDIENCE` | `jester-mcp` project id |
| `MCP_OIDC_ALLOWED_CLIENT_IDS` | e.g. `jester-mcp-codex` |
| `MCP_OIDC_INTROSPECTION_CLIENT_ID` / `_SECRET` | `jester-mcp-api` |
| `MCP_HOMESTACKS_PROJECT_ID` | Homestacks **role** project id for introspection role claim |
| `MCP_ROLE_READER_ENABLED` | Leave `false` (deprecated PAT grant search) |

RFC 9728: `GET /api/.well-known/oauth-protected-resource/mcp`.

## Tools

| Tool | Scope |
|------|--------|
| `jester_search_memes` | Library search / filters |
| `jester_posting_calendar_preview` | Read-only schedule preview |
| `jester_create_draft` | Draft-only; `idempotencyKey` for safe retries |

Draft idempotency: advisory lock + `mcp.create_draft` audit row per actor/key;
body mismatch → `422 idempotency_key_reused`. Human attribution: `createdById` +
`mcp.draft.create` audit.

## Rollout gates (after Wardrobe)

1. Homestacks Crossplane: `jester-mcp` project + clients above; ESO secret to
   `jester-system` (no change to `jester-oidc` / native gateway).
2. Confirm role reader API/scopes; set `MCP_ROLE_READER_ENABLED=true`.
3. MCP ingress: follow Wardrobe’s exact-path gateway pattern; do **not** assume
   oauth2-proxy skip forwards opaque Bearer correctly until verified; keep browser
   auth on existing routes unchanged.
4. Two-user matrix with chosen client (Codex first).
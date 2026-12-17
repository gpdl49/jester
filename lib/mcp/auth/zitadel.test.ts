import { afterEach, describe, expect, it, vi } from "vitest";
import { zitadelIntrospectAccessToken } from "@/lib/mcp/auth/zitadel";
import { resetMcpConfigCache } from "@/lib/mcp/config";

describe("zitadelIntrospectAccessToken", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_OIDC_ISSUER;
		delete process.env.MCP_OIDC_INTROSPECTION_CLIENT_ID;
		delete process.env.MCP_OIDC_INTROSPECTION_CLIENT_SECRET;
	});

	it("maps a successful introspection payload", async () => {
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_INTROSPECTION_CLIENT_ID = "api";
		process.env.MCP_OIDC_INTROSPECTION_CLIENT_SECRET = "secret";
		resetMcpConfigCache();

		const fetcher = vi.fn<typeof fetch>(async () =>
			Response.json({
				active: true,
				iss: "https://z.example",
				sub: "user-1",
				aud: "jester-mcp-project",
				client_id: "jester-mcp-codex",
				exp: Math.floor(Date.now() / 1000) + 3600,
			}),
		);

		const claims = await zitadelIntrospectAccessToken("opaque", fetcher);
		expect(claims?.sub).toBe("user-1");
		expect(fetcher).toHaveBeenCalledOnce();
		expect(String(fetcher.mock.calls[0]?.[0])).toContain(
			"/oauth/v2/introspect",
		);
	});
});

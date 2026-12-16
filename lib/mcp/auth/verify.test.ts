import { afterEach, describe, expect, it } from "vitest";
import { McpAuthError } from "@/lib/mcp/auth/types";
import {
	createConfiguredVerifier,
	setAccessTokenVerifier,
} from "@/lib/mcp/auth/verify";
import { resetMcpConfigCache } from "@/lib/mcp/config";

describe("mcp token verifier", () => {
	afterEach(() => {
		resetMcpConfigCache();
		setAccessTokenVerifier(undefined);
		delete process.env.MCP_EXPOSURE_ENABLED;
		delete process.env.MCP_OIDC_ISSUER;
		delete process.env.MCP_OIDC_AUDIENCE;
		delete process.env.MCP_OIDC_ALLOWED_CLIENT_IDS;
	});

	it("accepts a configured test bearer with matching issuer, audience and client", async () => {
		process.env.MCP_EXPOSURE_ENABLED = "true";
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_AUDIENCE = "jester-mcp-project";
		process.env.MCP_OIDC_ALLOWED_CLIENT_IDS = "mcp-client";

		const verifier = createConfiguredVerifier(() => null);
		const identity = await verifier.verify(
			"test:alice:jester-mcp-project:jester",
		);
		expect(identity.sub).toBe("alice");
		expect(identity.clientId).toBe("mcp-client");
		expect(identity.groups).toEqual(["jester"]);
	});

	it("rejects wrong audience", async () => {
		process.env.MCP_EXPOSURE_ENABLED = "true";
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_AUDIENCE = "expected-project-aud";
		process.env.MCP_OIDC_ALLOWED_CLIENT_IDS = "mcp-client";
		resetMcpConfigCache();

		const verifier = createConfiguredVerifier(() => null);
		await expect(
			verifier.verify("test:alice:foreign-project-aud:jester"),
		).rejects.toBeInstanceOf(McpAuthError);
	});
});

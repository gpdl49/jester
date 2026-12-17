import { afterEach, describe, expect, it } from "vitest";
import { GET as metadataGET } from "@/app/.well-known/oauth-protected-resource/mcp/route";
import { GET, POST } from "@/app/mcp/route";
import { resetMcpConfigCache } from "@/lib/mcp/config";

const MCP_HOST = "jester-mcp.vidur.xyz";

describe("canonical MCP routes", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_EXPOSURE_ENABLED;
		delete process.env.MCP_RESOURCE_URL;
		delete process.env.MCP_OIDC_ISSUER;
	});

	it("returns 404 while exposure is disabled", async () => {
		process.env.MCP_RESOURCE_URL = `https://${MCP_HOST}/mcp`;
		resetMcpConfigCache();
		const req = new Request(`https://${MCP_HOST}/mcp`, {
			method: "POST",
			headers: { host: MCP_HOST },
			body: "{}",
		});
		expect((await POST(req)).status).toBe(404);
	});

	it("returns 404 on wrong host when resource url is set", async () => {
		process.env.MCP_EXPOSURE_ENABLED = "true";
		process.env.MCP_RESOURCE_URL = `https://${MCP_HOST}/mcp`;
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_AUDIENCE = "aud-project";
		process.env.MCP_OIDC_ALLOWED_CLIENT_IDS = "codex";
		resetMcpConfigCache();
		const req = new Request("https://jester.example/mcp", {
			method: "GET",
			headers: { host: "jester.example" },
		});
		expect((await GET(req)).status).toBe(404);
	});

	it("serves RFC 9728 metadata on the resource host", async () => {
		process.env.MCP_EXPOSURE_ENABLED = "true";
		process.env.MCP_RESOURCE_URL = `https://${MCP_HOST}/mcp`;
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_AUDIENCE = "aud-project";
		process.env.MCP_OIDC_ALLOWED_CLIENT_IDS = "codex";
		resetMcpConfigCache();
		const req = new Request(
			`https://${MCP_HOST}/.well-known/oauth-protected-resource/mcp`,
			{ headers: { host: MCP_HOST } },
		);
		const res = await metadataGET(req);
		expect(res.status).toBe(200);
		const body = await res.json();
		expect(body.resource).toBe(`https://${MCP_HOST}/mcp`);
		expect(body.scopes_supported).toContain("offline_access");
	});
});

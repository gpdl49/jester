import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { GET, POST } from "@/app/api/mcp/route";
import type { User } from "@/lib/auth";
import {
	createConfiguredVerifier,
	setAccessTokenVerifier,
	testBearerClaims,
} from "@/lib/mcp/auth/verify";
import { resetMcpConfigCache } from "@/lib/mcp/config";
import { describeWithDb, resetDb } from "../helpers/db";
import { createMeme } from "../helpers/factories";
import { userId } from "../helpers/users";

describe("MCP HTTP route", () => {
	afterEach(() => {
		resetMcpConfigCache();
		setAccessTokenVerifier(undefined);
		delete process.env.MCP_EXPOSURE_ENABLED;
		delete process.env.MCP_OIDC_ISSUER;
		delete process.env.MCP_OIDC_AUDIENCE;
		delete process.env.MCP_OIDC_ALLOWED_CLIENT_IDS;
	});

	it("returns protected resource metadata without auth", async () => {
		process.env.PUBLIC_URL = "https://jester.example";
		resetMcpConfigCache();
		const res = await GET(
			new Request("https://jester.example/api/mcp?metadata=1"),
		);
		expect(res.status).toBe(200);
		const body = await res.json();
		expect(body.resource).toBe("https://jester.example/api/mcp");
		expect(body.authorization_servers).toBeUndefined();
	});

	it("returns 503 when exposure is disabled", async () => {
		const res = await POST(
			new Request("https://jester.example/api/mcp", {
				method: "POST",
				body: "{}",
			}),
		);
		expect(res.status).toBe(503);
	});

	it("returns 401 with metadata headers when exposure enabled but token missing", async () => {
		process.env.MCP_EXPOSURE_ENABLED = "true";
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_AUDIENCE = "jester-mcp";
		process.env.MCP_OIDC_ALLOWED_CLIENT_IDS = "mcp-client";
		process.env.PUBLIC_URL = "https://jester.example";
		resetMcpConfigCache();

		const res = await POST(
			new Request("https://jester.example/api/mcp", {
				method: "POST",
				headers: { "content-type": "application/json" },
				body: JSON.stringify({
					jsonrpc: "2.0",
					id: 1,
					method: "initialize",
					params: {
						protocolVersion: "2025-03-26",
						capabilities: {},
						clientInfo: { name: "test", version: "0" },
					},
				}),
			}),
		);
		expect(res.status).toBe(401);
		expect(res.headers.get("www-authenticate")).toMatch(/resource_metadata=/);
	});
});

describeWithDb("MCP tools integration", () => {
	beforeEach(async () => {
		await resetDb();
		process.env.MCP_EXPOSURE_ENABLED = "true";
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_AUDIENCE = "jester-mcp";
		process.env.MCP_OIDC_ALLOWED_CLIENT_IDS = "mcp-client";
		resetMcpConfigCache();
		setAccessTokenVerifier(createConfiguredVerifier(testBearerClaims));
	});

	afterEach(() => {
		resetMcpConfigCache();
		setAccessTokenVerifier(undefined);
	});

	it("calls jester_search_memes", async () => {
		await userId({
			sub: "alice",
			email: "alice@example.com",
			username: "alice",
			groups: ["jester"],
		} satisfies User);
		const meme = await createMeme({
			description: "hello mcp",
			status: "approved",
		});

		const token = "test:alice:jester-mcp:jester";
		const initRes = await POST(
			mcpRequest(token, {
				jsonrpc: "2.0",
				id: 1,
				method: "initialize",
				params: {
					protocolVersion: "2025-03-26",
					capabilities: {},
					clientInfo: { name: "vitest", version: "0" },
				},
			}),
		);
		expect(initRes.status).toBe(200);

		const res = await POST(
			mcpRequest(token, {
				jsonrpc: "2.0",
				id: 2,
				method: "tools/call",
				params: {
					name: "jester_search_memes",
					arguments: { q: "mcp", limit: 5 },
				},
			}),
		);
		expect(res.status).toBe(200);
		const payload = await res.json();
		const text = payload.result?.content?.[0]?.text ?? "";
		expect(text).toContain(meme.id);
	});
});

const MCP_ACCEPT = "application/json, text/event-stream";

function mcpRequest(token: string, body: unknown): Request {
	return new Request("https://jester.example/api/mcp", {
		method: "POST",
		headers: {
			authorization: `Bearer ${token}`,
			accept: MCP_ACCEPT,
			"content-type": "application/json",
		},
		body: JSON.stringify(body),
	});
}

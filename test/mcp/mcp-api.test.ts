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

	it("jester_create_draft requires idempotencyKey and replays safely", async () => {
		await userId({
			sub: "bob",
			email: "bob@example.com",
			username: "bob",
			groups: ["jester"],
		} satisfies User);
		const meme = await createMeme({ status: "approved" });
		const token = "test:bob:jester-mcp:jester";

		await POST(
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

		const missing = await POST(
			mcpRequest(token, {
				jsonrpc: "2.0",
				id: 10,
				method: "tools/call",
				params: {
					name: "jester_create_draft",
					arguments: { memeIds: [meme.id] },
				},
			}),
		);
		expect(missing.status).toBe(200);
		const missingBody = await missing.json();
		expect(missingBody.result?.isError).toBe(true);

		const args = {
			memeIds: [meme.id],
			idempotencyKey: "integration-draft-01",
		};
		const first = await POST(
			mcpRequest(token, {
				jsonrpc: "2.0",
				id: 11,
				method: "tools/call",
				params: { name: "jester_create_draft", arguments: args },
			}),
		);
		const firstBody = await first.json();
		expect(firstBody.result?.isError).toBeFalsy();
		const firstText = firstBody.result?.content?.[0]?.text ?? "";
		const firstDetail = JSON.parse(firstText);
		expect(firstDetail.status).toBe("draft");

		const replay = await POST(
			mcpRequest(token, {
				jsonrpc: "2.0",
				id: 12,
				method: "tools/call",
				params: { name: "jester_create_draft", arguments: args },
			}),
		);
		const replayBody = await replay.json();
		const replayDetail = JSON.parse(
			replayBody.result?.content?.[0]?.text ?? "{}",
		);
		expect(replayDetail.id).toBe(firstDetail.id);

		const otherMeme = await createMeme({ status: "approved" });
		const conflict = await POST(
			mcpRequest(token, {
				jsonrpc: "2.0",
				id: 13,
				method: "tools/call",
				params: {
					name: "jester_create_draft",
					arguments: {
						memeIds: [otherMeme.id],
						idempotencyKey: "integration-draft-01",
					},
				},
			}),
		);
		const conflictBody = await conflict.json();
		expect(conflictBody.result?.isError).toBe(true);
		const conflictText = conflictBody.result?.content?.[0]?.text ?? "";
		expect(conflictText).toContain("idempotency_key_reused");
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

import { afterEach, describe, expect, it } from "vitest";
import { validateIntrospection } from "@/lib/mcp/auth/introspection";
import { McpAuthError } from "@/lib/mcp/auth/types";
import { resetMcpConfigCache } from "@/lib/mcp/config";

describe("validateIntrospection", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_OIDC_ISSUER;
		delete process.env.MCP_OIDC_AUDIENCE;
		delete process.env.MCP_OIDC_ALLOWED_CLIENT_IDS;
	});

	function baseEnv() {
		process.env.MCP_OIDC_ISSUER = "https://z.example";
		process.env.MCP_OIDC_AUDIENCE = "jester-mcp-project";
		process.env.MCP_OIDC_ALLOWED_CLIENT_IDS = "jester-mcp-client,other-allowed";
		resetMcpConfigCache();
	}

	it("accepts matching audience and allowlisted client_id", () => {
		baseEnv();
		const identity = validateIntrospection({
			active: true,
			iss: "https://z.example",
			sub: "user-1",
			aud: "jester-mcp-project",
			client_id: "jester-mcp-client",
			groups: ["jester"],
		});
		expect(identity.sub).toBe("user-1");
		expect(identity.clientId).toBe("jester-mcp-client");
	});

	it("rejects correct audience with a foreign client_id", () => {
		baseEnv();
		expect(() =>
			validateIntrospection({
				active: true,
				iss: "https://z.example",
				sub: "user-1",
				aud: "jester-mcp-project",
				client_id: "wardrobe-mcp-client",
				groups: ["jester"],
			}),
		).toThrow(McpAuthError);
	});

	it("rejects foreign project audience even with allowlisted client", () => {
		baseEnv();
		expect(() =>
			validateIntrospection({
				active: true,
				iss: "https://z.example",
				sub: "user-1",
				aud: "wardrobe-mcp-project",
				client_id: "jester-mcp-client",
				groups: ["jester"],
			}),
		).toThrow(McpAuthError);
	});

	it("requires jester-mcp and API audiences when both configured", () => {
		baseEnv();
		process.env.MCP_OIDC_API_AUDIENCE = "jester-mcp-api-aud";
		resetMcpConfigCache();
		expect(() =>
			validateIntrospection({
				active: true,
				iss: "https://z.example",
				sub: "user-1",
				aud: ["jester-mcp-project"],
				client_id: "jester-mcp-client",
				groups: ["jester"],
			}),
		).toThrow(McpAuthError);
		const identity = validateIntrospection({
			active: true,
			iss: "https://z.example",
			sub: "user-1",
			aud: ["jester-mcp-project", "jester-mcp-api-aud"],
			client_id: "jester-mcp-client",
			groups: ["jester"],
		});
		expect(identity.sub).toBe("user-1");
	});

	it("rejects inactive introspection", () => {
		baseEnv();
		expect(() =>
			validateIntrospection({
				active: false,
				iss: "https://z.example",
				sub: "user-1",
				aud: "jester-mcp-project",
				client_id: "jester-mcp-client",
			}),
		).toThrow(McpAuthError);
	});
});

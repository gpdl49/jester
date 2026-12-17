import { afterEach, describe, expect, it } from "vitest";
import { resetMcpConfigCache } from "@/lib/mcp/config";
import {
	mcpResourceHost,
	mcpResourceMetadataUrl,
	onMcpResourceHost,
} from "@/lib/mcp/host";

describe("mcp host helpers", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_RESOURCE_URL;
		delete process.env.PUBLIC_URL;
	});

	it("builds path-inserted metadata from MCP_RESOURCE_URL", () => {
		process.env.MCP_RESOURCE_URL = "https://jester-mcp.vidur.xyz/mcp";
		resetMcpConfigCache();
		expect(mcpResourceMetadataUrl()).toBe(
			"https://jester-mcp.vidur.xyz/.well-known/oauth-protected-resource/mcp",
		);
		expect(mcpResourceHost()).toBe("jester-mcp.vidur.xyz");
	});

	it("matches resource host on canonical requests", () => {
		process.env.MCP_RESOURCE_URL = "https://jester-mcp.vidur.xyz/mcp";
		resetMcpConfigCache();
		const ok = new Request("https://jester-mcp.vidur.xyz/mcp", {
			headers: { host: "jester-mcp.vidur.xyz" },
		});
		const bad = new Request("https://jester.example/api/mcp", {
			headers: { host: "jester.example" },
		});
		expect(onMcpResourceHost(ok)).toBe(true);
		expect(onMcpResourceHost(bad)).toBe(false);
	});
});

import { afterEach, describe, expect, it } from "vitest";
import {
	mcpConfig,
	mcpResourceUrl,
	resetMcpConfigCache,
} from "@/lib/mcp/config";

describe("mcp config", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_EXPOSURE_ENABLED;
		delete process.env.MCP_OIDC_ISSUER;
		delete process.env.PUBLIC_URL;
	});

	it("defaults exposure to disabled", () => {
		expect(mcpConfig().MCP_EXPOSURE_ENABLED).toBe(false);
	});

	it("requires oauth settings when exposure is enabled", () => {
		process.env.MCP_EXPOSURE_ENABLED = "true";
		resetMcpConfigCache();
		expect(() => mcpConfig()).toThrow();
	});

	it("builds resource metadata url from PUBLIC_URL", () => {
		process.env.PUBLIC_URL = "https://jester.example";
		resetMcpConfigCache();
		expect(mcpResourceUrl()).toBe("https://jester.example/api/mcp");
	});
});

import { afterEach, describe, expect, it } from "vitest";
import { createJesterAppPolicy } from "@/lib/mcp/auth/policy";
import { McpAuthError } from "@/lib/mcp/auth/types";
import { resetMcpConfigCache } from "@/lib/mcp/config";

describe("mcp app policy", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.REQUIRED_GROUP;
	});

	it("requires the jester role from token groups", async () => {
		process.env.REQUIRED_GROUP = "jester";
		const policy = createJesterAppPolicy();
		await expect(
			policy.authorize({
				iss: "https://z",
				sub: "bob",
				clientId: "c",
				groups: [],
				active: true,
			}),
		).rejects.toBeInstanceOf(McpAuthError);
	});
});

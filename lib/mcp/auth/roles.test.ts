import { afterEach, describe, expect, it, vi } from "vitest";
import { createHomestacksGrantRoleReader } from "@/lib/mcp/auth/roles";
import { resetMcpConfigCache } from "@/lib/mcp/config";

describe("Homestacks grant role reader", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_ZITADEL_API_ORIGIN;
		delete process.env.MCP_ROLE_READER_TOKEN;
		delete process.env.MCP_HOMESTACKS_ROLE_PROJECT_ID;
	});

	it("returns active role keys for the subject", async () => {
		process.env.MCP_ROLE_READER_ENABLED = "true";
		process.env.MCP_ZITADEL_API_ORIGIN = "https://z.example";
		process.env.MCP_ROLE_READER_TOKEN = "reader-token";
		process.env.MCP_HOMESTACKS_ROLE_PROJECT_ID = "homestacks-project";
		resetMcpConfigCache();

		const fetcher = vi.fn(async () =>
			Response.json({
				result: [
					{
						state: "USER_GRANT_STATE_ACTIVE",
						roleKeys: ["jester", "jester-admin"],
					},
				],
			}),
		);

		const roles =
			await createHomestacksGrantRoleReader(fetcher).roleKeysForSub("user-9");
		expect(roles).toEqual(["jester", "jester-admin"]);
	});
});

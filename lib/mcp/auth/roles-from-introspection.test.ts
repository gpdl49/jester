import { afterEach, describe, expect, it } from "vitest";
import {
	homestacksProjectRolesClaimKey,
	roleKeysFromIntrospectionClaims,
} from "@/lib/mcp/auth/roles-from-introspection";
import { resetMcpConfigCache } from "@/lib/mcp/config";

describe("roleKeysFromIntrospectionClaims", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_HOMESTACKS_ROLE_PROJECT_ID;
	});

	it("reads Homestacks project roles from introspection", () => {
		process.env.MCP_HOMESTACKS_ROLE_PROJECT_ID = "homestacks-proj";
		resetMcpConfigCache();
		const key = homestacksProjectRolesClaimKey("homestacks-proj");
		const keys = roleKeysFromIntrospectionClaims({
			active: true,
			iss: "https://z",
			sub: "u",
			aud: "mcp-proj",
			client_id: "c",
			[key]: { jester: { jester: "" }, "jester-admin": { "jester-admin": "" } },
		});
		expect(keys.sort()).toEqual(["jester", "jester-admin"]);
	});
});

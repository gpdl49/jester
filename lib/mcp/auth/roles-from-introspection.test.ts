import { afterEach, describe, expect, it } from "vitest";
import {
	homestacksProjectRolesClaimKey,
	roleKeysFromHomestacksRolesClaim,
	roleKeysFromIntrospectionClaims,
} from "@/lib/mcp/auth/roles-from-introspection";
import { resetMcpConfigCache } from "@/lib/mcp/config";

const HOMESTACKS_PROJECT = "382791829931688161";
const HOMESTACKS_ORG = "382757101732167899";

describe("roleKeysFromHomestacksRolesClaim", () => {
	it("accepts roles granted under the Homestacks org", () => {
		const keys = roleKeysFromHomestacksRolesClaim(
			{
				jester: { [HOMESTACKS_ORG]: "vidur.xyz" },
				"jester-admin": { [HOMESTACKS_ORG]: "vidur.xyz" },
			},
			HOMESTACKS_ORG,
		);
		expect(keys.sort()).toEqual(["jester", "jester-admin"]);
	});

	it("ignores roles granted only under another org", () => {
		const keys = roleKeysFromHomestacksRolesClaim(
			{ jester: { "999999999999999999": "other.example" } },
			HOMESTACKS_ORG,
		);
		expect(keys).toEqual([]);
	});
});

describe("roleKeysFromIntrospectionClaims", () => {
	afterEach(() => {
		resetMcpConfigCache();
		delete process.env.MCP_HOMESTACKS_ROLE_PROJECT_ID;
		delete process.env.MCP_HOMESTACKS_ROLE_ORG_ID;
		delete process.env.MCP_VERIFIER_MODE;
	});

	function zitadelEnv() {
		process.env.MCP_VERIFIER_MODE = "zitadel";
		process.env.MCP_HOMESTACKS_ROLE_PROJECT_ID = HOMESTACKS_PROJECT;
		process.env.MCP_HOMESTACKS_ROLE_ORG_ID = HOMESTACKS_ORG;
		resetMcpConfigCache();
	}

	it("reads only the namespaced Homestacks project claim in zitadel mode", () => {
		zitadelEnv();
		const key = homestacksProjectRolesClaimKey(HOMESTACKS_PROJECT);
		const keys = roleKeysFromIntrospectionClaims({
			active: true,
			iss: "https://z",
			sub: "u",
			aud: "mcp-proj",
			client_id: "c",
			groups: ["jester"],
			[key]: { jester: { [HOMESTACKS_ORG]: "vidur.xyz" } },
		});
		expect(keys).toEqual(["jester"]);
	});

	it("denies generic project roles without the Homestacks namespaced claim", () => {
		zitadelEnv();
		expect(
			roleKeysFromIntrospectionClaims({
				active: true,
				iss: "https://z",
				sub: "u",
				aud: "mcp-proj",
				client_id: "c",
				"urn:zitadel:iam:org:project:roles": {
					jester: { [HOMESTACKS_ORG]: "vidur.xyz" },
				},
			}),
		).toEqual([]);
	});

	it("denies when the namespaced claim has the wrong org", () => {
		zitadelEnv();
		const key = homestacksProjectRolesClaimKey(HOMESTACKS_PROJECT);
		expect(
			roleKeysFromIntrospectionClaims({
				active: true,
				iss: "https://z",
				sub: "u",
				aud: "mcp-proj",
				client_id: "c",
				[key]: { jester: { "999999999999999999": "other.example" } },
			}),
		).toEqual([]);
	});

	it("still allows synthetic groups in test verifier mode", () => {
		process.env.MCP_VERIFIER_MODE = "test";
		process.env.MCP_HOMESTACKS_ROLE_PROJECT_ID = HOMESTACKS_PROJECT;
		process.env.MCP_HOMESTACKS_ROLE_ORG_ID = HOMESTACKS_ORG;
		resetMcpConfigCache();
		expect(
			roleKeysFromIntrospectionClaims({
				active: true,
				iss: "https://z",
				sub: "u",
				aud: "mcp",
				client_id: "c",
				groups: ["jester"],
			}),
		).toEqual(["jester"]);
	});
});

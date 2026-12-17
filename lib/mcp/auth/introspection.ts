import { roleKeysFromIntrospectionClaims } from "@/lib/mcp/auth/roles-from-introspection";
import { McpAuthError } from "@/lib/mcp/auth/types";
import {
	mcpAllowedClientIds,
	mcpConfig,
	mcpRequiredTokenAudiences,
} from "@/lib/mcp/config";
export type JwtClaims = {
	iss?: string;
	sub?: string;
	aud?: string | string[];
	client_id?: string;
	azp?: string;
	active?: boolean;
	"urn:zitadel:iam:org:project:roles"?: Record<string, Record<string, string>>;
	groups?: string[];
};

/**
 * Normalized opaque access-token introspection (Zitadel RFC 7662).
 * ID and refresh tokens must not be accepted as Bearer credentials; real
 * introspection returns active=false or omits required fields for those.
 */
export type IntrospectionClaims = {
	active: boolean;
	iss: string;
	sub: string;
	aud: string | string[];
	client_id: string;
	exp?: number;
	groups?: string[];
	"urn:zitadel:iam:org:project:roles"?: Record<string, Record<string, string>>;
} & Record<string, unknown>;

export type AccessTokenIntrospector = {
	introspect(accessToken: string): Promise<IntrospectionClaims | null>;
};

function audienceMatches(
	expected: string,
	aud: string | string[] | undefined,
): boolean {
	if (!aud) {
		return false;
	}
	if (Array.isArray(aud)) {
		return aud.includes(expected);
	}
	return aud === expected;
}

function allAudiencesPresent(
	required: string[],
	aud: string | string[] | undefined,
): boolean {
	return required.every((expected) => audienceMatches(expected, aud));
}

/**
 * Enforces the Homestacks proof contract: fixed issuer, verified sub,
 * **both** the dedicated MCP project audience and an allowlisted client_id.
 * Resource URIs are not used for app targeting (Zitadel ignored resource
 * indicators in the proof).
 */
export function validateIntrospection(claims: IntrospectionClaims): {
	iss: string;
	sub: string;
	clientId: string;
	groups: string[];
} {
	const cfg = mcpConfig();
	const issuer = cfg.MCP_OIDC_ISSUER;
	const requiredAud = mcpRequiredTokenAudiences(cfg);
	const allowedClients = mcpAllowedClientIds(cfg);
	if (!issuer || requiredAud.length === 0 || allowedClients.length === 0) {
		throw new McpAuthError(
			503,
			"mcp_not_configured",
			"MCP OAuth is not configured",
		);
	}

	if (!claims.active) {
		throw new McpAuthError(401, "invalid_token", "Token is not active");
	}
	if (!claims.iss || !claims.sub) {
		throw new McpAuthError(401, "invalid_token", "Invalid access token");
	}
	if (claims.iss !== issuer) {
		throw new McpAuthError(401, "invalid_token", "Unexpected token issuer");
	}
	if (!allAudiencesPresent(requiredAud, claims.aud)) {
		throw new McpAuthError(401, "invalid_token", "Unexpected token audience");
	}
	if (!claims.client_id || !allowedClients.includes(claims.client_id)) {
		throw new McpAuthError(401, "invalid_token", "OAuth client is not allowed");
	}
	if (claims.exp !== undefined && claims.exp <= Math.floor(Date.now() / 1000)) {
		throw new McpAuthError(401, "invalid_token", "Token has expired");
	}

	return {
		iss: claims.iss,
		sub: claims.sub,
		clientId: claims.client_id,
		groups: roleKeysFromIntrospectionClaims(claims),
	};
}

export function createIntrospectionVerifier(
	introspect: AccessTokenIntrospector,
) {
	return {
		async verify(accessToken: string) {
			if (!accessToken.trim()) {
				throw new McpAuthError(401, "invalid_token", "Invalid access token");
			}
			const raw = await introspect.introspect(accessToken);
			if (!raw) {
				throw new McpAuthError(401, "invalid_token", "Invalid access token");
			}
			const identity = validateIntrospection(raw);
			return { ...identity, active: true as const };
		},
	};
}

/** Maps test bearer tokens to synthetic introspection claims. */
export function testTokenIntrospection(
	token: string,
): IntrospectionClaims | null {
	if (mcpConfig().MCP_VERIFIER_MODE === "zitadel") {
		return null;
	}

	const parts = token.split(":");
	if (parts[0] !== "test" || parts.length < 3) {
		return null;
	}

	const cfg = mcpConfig();
	const defaultClient = mcpAllowedClientIds()[0] ?? "";

	let clientId = defaultClient;
	let sub: string;
	let aud: string;
	let roleList: string;

	// test:<sub>:<roles>
	if (parts.length === 3) {
		sub = parts[1] ?? "";
		roleList = parts[2] ?? "";
		aud = cfg.MCP_OIDC_AUDIENCE ?? "";
	} else if (parts.length === 4) {
		// test:<sub>:<audience>:<roles>
		sub = parts[1] ?? "";
		aud = parts[2] ?? "";
		roleList = parts[3] ?? "";
	} else if (parts.length === 5) {
		// test:<clientId>:<sub>:<audience>:<roles>
		clientId = parts[1] ?? defaultClient;
		sub = parts[2] ?? "";
		aud = parts[3] ?? "";
		roleList = parts[4] ?? "";
	} else {
		return null;
	}

	if (!sub) {
		return null;
	}

	return {
		active: true,
		iss: cfg.MCP_OIDC_ISSUER ?? "",
		sub,
		aud,
		client_id: clientId,
		groups: roleList ? roleList.split(",").filter(Boolean) : [],
	};
}

export function jwtClaimsToIntrospection(
	claims: JwtClaims,
): IntrospectionClaims | null {
	if (!claims.iss || !claims.sub || claims.active === false) {
		return null;
	}
	const clientId = claims.client_id ?? claims.azp;
	if (!clientId || !claims.aud) {
		return null;
	}
	return {
		active: true,
		iss: claims.iss,
		sub: claims.sub,
		aud: claims.aud,
		client_id: clientId,
		groups: claims.groups,
		"urn:zitadel:iam:org:project:roles":
			claims["urn:zitadel:iam:org:project:roles"],
	};
}

import type { Viewer } from "@/lib/auth";

/** Claims normalized from a verified OAuth access token (Bearer only). */
export type VerifiedAccessToken = {
	iss: string;
	sub: string;
	/** OAuth client that obtained the token (introspection client_id). */
	clientId: string;
	/** Role / group names for app policy (source TBD in Homestacks contract). */
	groups: string[];
	active: boolean;
};

export type AccessTokenVerifier = {
	verify(accessToken: string): Promise<VerifiedAccessToken>;
};

/** Maps a verified human identity to the app's Viewer (users.id + roles). */
export type McpAppPolicy = {
	authorize(identity: VerifiedAccessToken): Promise<Viewer>;
};

export class McpAuthError extends Error {
	constructor(
		readonly status: 401 | 403 | 503,
		readonly error: string,
		message: string,
		readonly headers?: Record<string, string>,
	) {
		super(message);
		this.name = "McpAuthError";
	}
}

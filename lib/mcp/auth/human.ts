import { McpAuthError } from "@/lib/mcp/auth/types";
import { mcpZitadelApiOrigin } from "@/lib/mcp/config";

type UserResponse = {
	user?: {
		userId?: string;
		state?: string;
		human?: unknown;
	};
};

/** Confirms the subject is an active human account (Zitadel v2 users API). */
export async function assertActiveHuman(
	sub: string,
	bearerToken: string,
	fetcher: typeof fetch = fetch,
): Promise<void> {
	const origin = mcpZitadelApiOrigin()?.replace(/\/$/, "");
	if (!origin) {
		return;
	}

	let response: Response;
	try {
		response = await fetcher(`${origin}/v2/users/${encodeURIComponent(sub)}`, {
			method: "GET",
			redirect: "error",
			cache: "no-store",
			signal: AbortSignal.timeout(10_000),
			headers: { Authorization: `Bearer ${bearerToken}` },
		});
	} catch {
		throw new McpAuthError(
			503,
			"identity_unavailable",
			"Identity profile is unavailable",
		);
	}

	if (!response.ok) {
		throw new McpAuthError(
			503,
			"identity_unavailable",
			"Identity profile is unavailable",
		);
	}

	const body = (await response.json()) as UserResponse;
	if (
		body.user?.userId !== sub ||
		body.user.state !== "USER_STATE_ACTIVE" ||
		!body.user.human
	) {
		throw new McpAuthError(
			401,
			"invalid_token",
			"Active human account required",
		);
	}
}

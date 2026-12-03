import { z } from "zod";
import { type RouteParams, withAuth } from "@/lib/http/handler";
import { requestSlideshow, slideshowUrl } from "@/lib/posts/service";

type Params = RouteParams<{ id: string }>;

export const POST = withAuth<Params>(async (_request, { params }, user) => {
	const id = z.uuid().parse((await params).id);
	await requestSlideshow(id, user.id);
	return Response.json({ accepted: true }, { status: 202 });
});

export const GET = withAuth<Params>(async (request, { params }) => {
	const id = z.uuid().parse((await params).id);
	const query = new URL(request.url).searchParams;
	const url = await slideshowUrl(id, query.has("download"));
	const headers = { "Cache-Control": "private, no-store" };
	if (query.has("status"))
		return Response.json({ ready: Boolean(url) }, { headers });
	if (!url)
		return Response.json(
			{ error: "not_ready", message: "Render the slideshow first" },
			{ status: 409, headers },
		);
	return new Response(null, {
		status: 302,
		headers: { ...headers, Location: url },
	});
});

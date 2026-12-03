import { execFile } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import sharp from "sharp";
import {
	getObjectBytes,
	headObject,
	instagramSlideshowKey,
	memeKey,
	putObject,
} from "@/lib/s3";
import { computeEdgeMedianColor } from "./padding";

const run = promisify(execFile);
const width = 1080;
const height = 1920;

export async function renderSlideshow(post: {
	id: string;
	slideSeconds: number | null;
	items: readonly { meme: { id: string; contentType: string } }[];
}): Promise<string> {
	const key = instagramSlideshowKey(post.id);
	if (await headObject(key)) return key;
	const seconds = post.slideSeconds ?? 4;
	if (
		!Number.isInteger(seconds) ||
		seconds < 2 ||
		seconds > 10 ||
		post.items.length < 2 ||
		post.items.length > 20
	) {
		throw new Error("Invalid slideshow length");
	}

	const directory = await mkdtemp(join(tmpdir(), "jester-reel-"));
	try {
		const manifest: string[] = [];
		for (const [index, { meme }] of post.items.entries()) {
			const bytes = await getObjectBytes(
				memeKey(meme.id, "original", meme.contentType),
			);
			const background = await computeEdgeMedianColor(bytes);
			const name = `panel-${index}.png`;
			await sharp(bytes)
				.autoOrient()
				.resize(width, height, { fit: "contain", background })
				.flatten({ background })
				.toColourspace("srgb")
				.png()
				.toFile(join(directory, name));
			manifest.push(`file '${name}'`, `duration ${seconds}`);
		}
		// Concat's final duration applies only when there is a following frame.
		manifest.push(`file 'panel-${post.items.length - 1}.png'`);
		await writeFile(join(directory, "panels.txt"), `${manifest.join("\n")}\n`);
		await run(
			"ffmpeg",
			[
				"-nostdin",
				"-loglevel",
				"error",
				"-f",
				"concat",
				"-safe",
				"1",
				"-threads",
				"1",
				"-i",
				"panels.txt",
				"-t",
				String(seconds * post.items.length),
				"-vf",
				"fps=30",
				"-filter_threads",
				"1",
				"-c:v",
				"libx264",
				"-threads",
				"2",
				"-preset",
				"fast",
				"-pix_fmt",
				"yuv420p",
				"-movflags",
				"+faststart",
				"slideshow.mp4",
			],
			{ cwd: directory, timeout: 360_000, maxBuffer: 128 * 1024 },
		);
		await putObject(
			key,
			await readFile(join(directory, "slideshow.mp4")),
			"video/mp4",
		);
		return key;
	} finally {
		await rm(directory, { recursive: true, force: true });
	}
}

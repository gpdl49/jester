import sharp from "sharp";
import type { ExpectedCrop } from "./evaluation";
import type { AutoCropImage, NormalizedCrop } from "./index";
import type { AutoCropTextRegion } from "./layout";

const width = 512;
const height = 1024;

function box(x: number, y: number, w: number, h: number): NormalizedCrop {
	return { x: x / width, y: y / height, width: w / width, height: h / height };
}

const fullWidth = (top: number, bottom: number) =>
	box(0, top, width, bottom - top);

function rect(x: number, y: number, w: number, h: number, fill: string) {
	return `<rect x="${x}" y="${y}" width="${w}" height="${h}" fill="${fill}"/>`;
}

function text(x: number, y: number, value: string, fill = "#fff", size = 24) {
	return `<text x="${x}" y="${y}" fill="${fill}" font-family="sans-serif" font-size="${size}">${value}</text>`;
}

function panel(top: number, h: number, fill: string) {
	return [
		rect(0, top, width, h, fill),
		`<circle cx="260" cy="${top + h / 2}" r="75" fill="#f5b642"/>`,
		`<path d="M180 ${top + h - 25} l80 -115 100 115 Z" fill="#7b3060"/>`,
	].join("");
}

function chrome(top: number, bottom: number, dark = false) {
	const background = dark ? "#15171e" : "#f0f2f5";
	const ink = dark ? "#e5e8ee" : "#242830";
	return [
		rect(0, 0, width, top, background),
		text(24, 36, "9:41     •••", ink, 18),
		text(24, top - 22, "‹   Community feed", ink),
		rect(0, bottom, width, height - bottom, background),
		text(24, bottom + 40, "♡  Like      Share      ⋯", ink),
		rect(196, 1000, 120, 6, ink),
	].join("");
}

function textRegion(
	x: number,
	y: number,
	w: number,
	h: number,
): AutoCropTextRegion {
	const { x: left, y: top, width, height } = box(x, y, w, h);
	return {
		quad: [
			{ x: left, y: top },
			{ x: left + width, y: top },
			{ x: left + width, y: top + height },
			{ x: left, y: top + height },
		],
		confidence: 0.95,
	};
}

interface Fixture {
	id: string;
	draw: string;
	expected: ExpectedCrop;
	textRegions?: readonly AutoCropTextRegion[];
}

const fixtures: readonly Fixture[] = [
	{
		id: "light-feed-with-caption-and-watermark",
		textRegions: [
			textRegion(16, 208, 400, 32),
			textRegion(16, 792, 400, 40),
			textRegion(384, 736, 112, 24),
		],
		draw:
			chrome(160, 864) +
			rect(0, 160, width, 704, "#111824") +
			text(24, 235, "Me after one small change") +
			panel(256, 512, "#26576e") +
			text(24, 825, "Now everything is blue.") +
			text(392, 753, "@fake-meme", "#fff", 14),
		expected: {
			kind: "suggestion",
			crop: fullWidth(160, 864),
			retain: [
				{ label: "headline", rect: box(16, 208, 400, 32) },
				{ label: "embedded caption", rect: box(16, 792, 400, 40) },
				{ label: "watermark", rect: box(384, 736, 112, 24) },
			],
			remove: [
				{ label: "feed header", rect: fullWidth(0, 160) },
				{ label: "feed actions and navigation", rect: fullWidth(864, height) },
			],
		},
	},
	{
		id: "dark-feed-with-multiple-panels",
		textRegions: [textRegion(16, 144, 320, 32), textRegion(16, 856, 320, 32)],
		draw:
			chrome(128, 896, true) +
			panel(128, 384, "#383443") +
			text(24, 170, "Before the update") +
			panel(512, 384, "#30313d") +
			text(24, 882, "After the update"),
		expected: {
			kind: "suggestion",
			crop: fullWidth(128, 896),
			retain: [
				{ label: "first panel and its text", rect: fullWidth(128, 512) },
				{ label: "second panel and its text", rect: fullWidth(512, 896) },
			],
			remove: [
				{ label: "dark header", rect: fullWidth(0, 128) },
				{ label: "dark actions", rect: fullWidth(896, height) },
			],
		},
	},
	{
		id: "chat-as-meme",
		textRegions: [
			textRegion(24, 88, 248, 32),
			textRegion(40, 264, 280, 32),
			textRegion(112, 439, 320, 32),
			textRegion(24, 800, 176, 32),
		],
		draw: [
			rect(0, 0, width, height, "#f8f3e4"),
			rect(0, 0, width, 160, "#113d37"),
			text(24, 112, "‹   Fictional group"),
			rect(24, 232, 392, 120, "#fff"),
			text(40, 290, "Is the camera on?", "#20242a"),
			rect(96, 400, 392, 144, "#cdedcf"),
			text(112, 465, "Yes, the cat started it.", "#20242a"),
			text(342, 527, "10:38 ✓✓", "#244a45", 16),
			rect(0, 752, width, 272, "#dee8e5"),
			text(24, 825, "Message…", "#384244"),
		].join(""),
		expected: {
			kind: "suggestion",
			crop: fullWidth(160, 752),
			retain: [
				{ label: "question bubble", rect: box(24, 232, 392, 120) },
				{ label: "reply and timestamp", rect: box(96, 400, 392, 144) },
			],
			remove: [
				{
					label: "chat toolbar with private group name",
					rect: fullWidth(0, 160),
				},
				{ label: "chat composer", rect: fullWidth(752, height) },
			],
		},
	},
	{
		id: "already-cropped",
		textRegions: [textRegion(16, 24, 300, 32), textRegion(16, 976, 352, 32)],
		draw:
			panel(0, height, "#42495c") +
			text(24, 48, "Keep the title.") +
			text(24, 1000, "The bottom line is part of it."),
		expected: { kind: "abstention", reason: "already-cropped" },
	},
	{
		id: "ambiguous-border",
		textRegions: [textRegion(16, 68, 320, 32), textRegion(16, 948, 320, 32)],
		draw:
			rect(0, 0, width, height, "#191a20") +
			panel(112, 800, "#24242e") +
			text(24, 92, "Read the top line") +
			text(24, 972, "And the bottom line"),
		expected: { kind: "abstention", reason: "low-confidence" },
	},
	{
		id: "caption-straddles-apparent-footer",
		draw:
			chrome(160, 864) +
			panel(160, 704, "#24324e") +
			rect(16, 832, 400, 64, "#622746") +
			text(32, 870, "This caption belongs to the meme."),
		textRegions: [textRegion(24, 848, 400, 32)],
		expected: {
			kind: "abstention",
			reason: "low-confidence",
			retain: [{ label: "straddling caption", rect: box(24, 848, 400, 32) }],
		},
	},
	{
		id: "holdout-caption-entirely-in-apparent-footer",
		draw:
			chrome(160, 800) +
			panel(160, 640, "#24324e") +
			rect(16, 800, 480, 100, "#f0f2f5") +
			text(24, 872, "That was the entire joke.", "#20242a"),
		textRegions: [textRegion(16, 848, 392, 32)],
		expected: {
			kind: "abstention",
			reason: "low-confidence",
			retain: [{ label: "detached caption", rect: box(16, 848, 392, 32) }],
		},
	},
];

export async function loadAutoCropFixtures() {
	return Promise.all(
		fixtures.map(async ({ id, draw, expected, textRegions = [] }) => {
			const bytes = await sharp(
				Buffer.from(
					`<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}">${draw}</svg>`,
				),
			)
				.png()
				.toBuffer();
			const image: AutoCropImage = { bytes, contentType: "image/png" };
			return { id, image, expected, textRegions };
		}),
	);
}

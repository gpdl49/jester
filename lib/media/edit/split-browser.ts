import type { SplitPanel } from "./split";

async function isAnimatedScreenshot(blob: Blob) {
	const header = new DataView(await blob.slice(0, 21).arrayBuffer());
	if (header.byteLength < 21) return false;
	// Extended WebP stores an animation flag in the VP8X feature byte.
	if (
		header.getUint32(0) === 0x52494646 && // RIFF
		header.getUint32(8) === 0x57454250 && // WEBP
		header.getUint32(12) === 0x56503858 // VP8X
	) {
		return (header.getUint8(20) & 0x02) !== 0;
	}
	if (header.getBigUint64(0) !== 0x89504e470d0a1a0an) return false;

	// APNG's animation control chunk must appear before any image data.
	for (let offset = 8; offset + 12 <= blob.size; ) {
		const chunk = new DataView(
			await blob.slice(offset, offset + 8).arrayBuffer(),
		);
		const type = chunk.getUint32(4);
		if (type === 0x6163544c) return true; // acTL
		if (type === 0x49444154 || type === 0x49454e44) return false; // IDAT or IEND
		offset += 12 + chunk.getUint32(0);
	}
	return false;
}

export async function openScreenshot(src: string, signal: AbortSignal) {
	const response = await fetch(src, { signal });
	if (!response.ok)
		throw new Error("Couldn’t retrieve the original screenshot.");
	const blob = await response.blob();
	if (await isAnimatedScreenshot(blob)) {
		throw new Error("Choose a still PNG, JPEG or WebP to split.");
	}
	signal.throwIfAborted();
	const image = await createImageBitmap(blob, {
		imageOrientation: "from-image",
	});
	if (signal.aborted) {
		image.close();
		signal.throwIfAborted();
	}
	const url = URL.createObjectURL(blob);
	return {
		image,
		url,
		close() {
			image.close();
			URL.revokeObjectURL(url);
		},
	};
}

export function drawScreenshotPanel(
	canvas: HTMLCanvasElement,
	source: ImageBitmap,
	panel: SplitPanel,
	maxEdge = Infinity,
) {
	const scale = Math.min(1, maxEdge / Math.max(source.width, panel.height));
	canvas.width = Math.max(1, Math.round(source.width * scale));
	canvas.height = Math.max(1, Math.round(panel.height * scale));
	const context = canvas.getContext("2d");
	if (!context) throw new Error("Couldn’t create an image canvas.");

	context.drawImage(
		source,
		0,
		panel.top,
		source.width,
		panel.height,
		0,
		0,
		canvas.width,
		canvas.height,
	);
}

export async function exportScreenshotPanel(
	source: ImageBitmap,
	panel: SplitPanel,
) {
	const canvas = document.createElement("canvas");
	try {
		drawScreenshotPanel(canvas, source, panel);
		return await new Promise<Blob>((resolve, reject) => {
			canvas.toBlob((blob) => {
				if (blob) resolve(blob);
				else reject(new Error("Couldn’t encode this panel."));
			}, "image/png");
		});
	} finally {
		// Free the full-size canvas backing store after encoding.
		canvas.width = 0;
		canvas.height = 0;
	}
}

export function downloadScreenshotPanel(blob: Blob, filename: string) {
	const url = URL.createObjectURL(blob);
	const link = document.createElement("a");
	link.href = url;
	link.download = filename;
	document.body.append(link);
	link.click();
	link.remove();
	// Browsers may start reading the object URL after this event returns.
	window.setTimeout(() => URL.revokeObjectURL(url), 30_000);
}

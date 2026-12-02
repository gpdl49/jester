"use client";

import Image from "next/image";
import { useEffect, useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import type { NormalizedCrop } from "@/lib/media/edit/geometry";
import {
	drawEditPreview,
	type ImageCaption,
	MAX_IMAGE_CAPTION_LENGTH,
	MAX_IMAGE_CAPTIONS,
} from "@/lib/media/edit/preview";

const CROP_STEPS = 1000;
const FULL_FRAME = { left: 0, top: 0, right: CROP_STEPS, bottom: CROP_STEPS };
const cropEdges = [
	{ edge: "left", opposite: "right", label: "Left edge", start: true },
	{ edge: "right", opposite: "left", label: "Right edge", start: false },
	{ edge: "top", opposite: "bottom", label: "Top edge", start: true },
	{ edge: "bottom", opposite: "top", label: "Bottom edge", start: false },
] as const;

function frameToCrop(frame: typeof FULL_FRAME): NormalizedCrop {
	return {
		x: frame.left / CROP_STEPS,
		y: frame.top / CROP_STEPS,
		width: (frame.right - frame.left) / CROP_STEPS,
		height: (frame.bottom - frame.top) / CROP_STEPS,
	};
}

export function MemeImageEditor({
	src,
	alt,
	width,
	height,
	onClose,
}: {
	src: string;
	alt: string;
	width: number;
	height: number;
	onClose: () => void;
}) {
	const [frame, setFrame] = useState(FULL_FRAME);
	const [captions, setCaptions] = useState<(ImageCaption & { id: number })[]>(
		[],
	);
	const [preview, setPreview] = useState(false);
	const [imageState, setImageState] = useState<"loading" | "ready" | "error">(
		"loading",
	);
	const [previewError, setPreviewError] = useState(false);
	const nextCaptionId = useRef(0);
	const image = useRef<HTMLImageElement>(null);
	const canvas = useRef<HTMLCanvasElement>(null);

	const crop = frameToCrop(frame);

	useEffect(() => {
		if (!canvas.current || !image.current || imageState !== "ready") return;
		try {
			// Drawing works with the existing presigned display URL. Preview
			// requires no canvas pixel readback or upload.
			drawEditPreview(
				canvas.current,
				image.current,
				frameToCrop(frame),
				captions,
			);
			setPreviewError(false);
		} catch {
			setPreviewError(true);
		}
	}, [captions, frame, imageState]);

	function updateCaption(id: number, patch: Partial<ImageCaption>) {
		setPreview(true);
		setCaptions((current) =>
			current.map((caption) =>
				caption.id === id ? { ...caption, ...patch } : caption,
			),
		);
	}

	return (
		<section
			aria-label="Image editor"
			className="space-y-4 rounded-2xl border border-line bg-surface p-4"
		>
			<div className="flex flex-wrap items-center justify-between gap-2">
				<h2 className="font-semibold text-fg">Image editor</h2>
				<div className="flex flex-wrap gap-2">
					<Button
						type="button"
						size="sm"
						variant="secondary"
						onClick={() => {
							setFrame(FULL_FRAME);
							setCaptions([]);
							setPreview(false);
						}}
					>
						Reset edits
					</Button>
					<Button type="button" size="sm" variant="secondary" onClick={onClose}>
						Close editor
					</Button>
				</div>
			</div>
			<p className="text-sm text-muted">
				Preview only. Closing the editor discards these edits.
			</p>
			{imageState === "loading" && (
				<p role="status" className="text-sm text-muted">
					Loading image…
				</p>
			)}
			{imageState === "error" && (
				<p role="alert" className="text-sm text-danger">
					Couldn’t load this image. Close and reopen the editor to retry.
				</p>
			)}
			{previewError && (
				<p role="alert" className="text-sm text-danger">
					Couldn’t render the image preview.
				</p>
			)}
			<div className="space-y-3" hidden={imageState !== "ready"}>
				<fieldset className="flex flex-wrap gap-2" aria-label="Image view">
					<Button
						type="button"
						size="sm"
						variant={!preview ? "primary" : "secondary"}
						aria-pressed={!preview}
						onClick={() => setPreview(false)}
					>
						Crop view
					</Button>
					<Button
						type="button"
						size="sm"
						variant={preview ? "primary" : "secondary"}
						aria-pressed={preview}
						onClick={() => setPreview(true)}
					>
						Preview
					</Button>
				</fieldset>
				<div className="flex justify-center overflow-hidden rounded-lg bg-canvas">
					<div className="relative overflow-hidden" hidden={preview}>
						<Image
							ref={image}
							src={src}
							alt={alt}
							width={width}
							height={height}
							unoptimized
							loading="eager"
							onLoad={() => setImageState("ready")}
							onError={() => setImageState("error")}
							className="block h-auto max-h-[60vh] w-auto max-w-full"
						/>
						<div
							aria-hidden="true"
							className="pointer-events-none absolute border-2 border-white shadow-[0_0_0_9999px_rgb(0_0_0/0.55)]"
							style={{
								left: `${crop.x * 100}%`,
								top: `${crop.y * 100}%`,
								width: `${crop.width * 100}%`,
								height: `${crop.height * 100}%`,
							}}
						/>
					</div>
					<canvas
						ref={canvas}
						role="img"
						aria-label={[
							alt,
							...captions
								.map(({ text }) => text.trim().replace(/\s+/g, " "))
								.filter(Boolean),
						].join(". ")}
						hidden={!preview || previewError}
						className="max-h-[60vh] max-w-full object-contain"
					/>
				</div>
				{!preview && (
					<fieldset className="grid grid-cols-1 gap-2 rounded-lg border border-line px-3 pb-3 sm:grid-cols-2">
						<legend className="px-1 text-sm font-medium">
							Crop boundaries
						</legend>
						{cropEdges.map(({ edge, opposite, label, start }) => (
							<label key={edge} className="flex flex-col gap-1 text-sm">
								<span>
									{label}{" "}
									<span className="text-muted">{frame[edge] / 10}%</span>
								</span>
								<input
									aria-label={label}
									aria-valuetext={`${frame[edge] / 10}%`}
									type="range"
									min={start ? 0 : frame[opposite] + 1}
									max={start ? frame[opposite] - 1 : CROP_STEPS}
									value={frame[edge]}
									onChange={(event) =>
										setFrame({
											...frame,
											[edge]: event.currentTarget.valueAsNumber,
										})
									}
								/>
							</label>
						))}
						<Button
							type="button"
							size="sm"
							variant="secondary"
							className="justify-self-start"
							onClick={() => setFrame(FULL_FRAME)}
						>
							Reset crop
						</Button>
					</fieldset>
				)}
				<div className="space-y-3">
					<div className="flex flex-wrap items-center justify-between gap-2">
						<h3 className="text-sm font-medium">Image captions</h3>
						<Button
							type="button"
							size="sm"
							variant="secondary"
							disabled={captions.length >= MAX_IMAGE_CAPTIONS}
							onClick={() => {
								const id = nextCaptionId.current++;
								setCaptions([
									...captions,
									{ id, text: "", x: 0.5, y: captions.length === 0 ? 1 : 0 },
								]);
								setPreview(true);
							}}
						>
							Add image caption
						</Button>
					</div>
					{captions.map((caption, index) => (
						<fieldset
							key={caption.id}
							className="space-y-2 rounded-lg border border-line px-3 pb-3"
						>
							<legend className="px-1 text-sm font-medium">
								Caption {index + 1}
							</legend>
							<label className="block text-sm">
								Text
								<textarea
									className="mt-1 block w-full rounded-md border border-line bg-canvas p-2"
									rows={2}
									maxLength={MAX_IMAGE_CAPTION_LENGTH}
									value={caption.text}
									onChange={(event) =>
										updateCaption(caption.id, {
											text: event.currentTarget.value,
										})
									}
								/>
							</label>
							<div className="grid gap-2 sm:grid-cols-2">
								{(["x", "y"] as const).map((axis) => (
									<label key={axis} className="flex flex-col gap-1 text-sm">
										{axis === "x" ? "Horizontal position" : "Vertical position"}
										<input
											type="range"
											min={0}
											max={100}
											value={caption[axis] * 100}
											onChange={(event) =>
												updateCaption(caption.id, {
													[axis]: event.currentTarget.valueAsNumber / 100,
												})
											}
										/>
									</label>
								))}
							</div>
							<Button
								type="button"
								size="sm"
								variant="secondary"
								onClick={() =>
									setCaptions((current) =>
										current.filter(({ id }) => id !== caption.id),
									)
								}
							>
								Remove caption
							</Button>
						</fieldset>
					))}
				</div>
			</div>
		</section>
	);
}

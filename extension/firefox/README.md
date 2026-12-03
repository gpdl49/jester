# Save to Jester for Firefox

A Firefox extension that saves images from any page to Jester. Right-click
an image and choose:

- **Save image to Jester** uploads it as it is. A notification confirms the
  save; click it to open the library.
- **Split or trim, then save to Jester…** opens the image in a new tab. Blank
  gaps between stacked memes become suggested cuts, and blank borders are
  trimmed from each part. Click the image to add a cut, drag a line to move
  it and use × to remove it. Untick parts you don't want, then save. Animated
  images are saved whole.

Uploads use Jester's direct-upload API (`POST /api/uploads`, a PUT to the
presigned S3 URL, then `POST /api/uploads/{id}/complete`), so saved images
skip triage like drag-and-drop uploads. The extension sends Jester requests
with your Jester sign-in cookie in this browser. If a save reports that you
are signed out, open Jester, sign in and try again. The S3 upload carries no
cookies.

JPEG, PNG, WebP and GIF are uploaded byte for byte. Other formats (AVIF, SVG,
BMP) are converted to PNG. Split parts of a JPEG stay JPEG; other split parts
are PNG. Anything over Jester's 25 MiB limit is re-encoded as JPEG.

## Install

Firefox only installs signed extensions permanently, except in Developer
Edition and Nightly.

- **Try it**: open `about:debugging#/runtime/this-firefox`, choose **Load
  Temporary Add-on…** and pick `extension/firefox/manifest.json`. The add-on
  stays until Firefox restarts.
- **Keep it in Developer Edition**: set `xpinstall.signatures.required` to
  `false` in `about:config`, build the package (below) and open it with
  **Install Add-on From File…** in `about:addons`.
- **Keep it in release Firefox**: sign the package as an unlisted add-on on
  addons.mozilla.org (for example `web-ext sign --channel unlisted` with AMO
  API credentials) and install the signed `.xpi`.

Build the package from the repository root:

```sh
cd extension/firefox
zip -r -FS ../../save-to-jester.xpi . -x '*.test.ts' -x README.md -x '.*'
```

Open the add-on's **Preferences** to change the Jester address (default
`https://jester.vidur.xyz`) and to check the connection. For local
development use `http://localhost:3000`; HTTP is only accepted for local
addresses.

## Develop

The extension is plain ES modules with no build step. `lib/` holds the
logic: `split.js` (gap detection, trimming and cut geometry), `image.js`
(format sniffing and animation detection), `jester.js` (the upload client)
and `canvas.js` (decoding and encoding in the browser). Unit tests
(`*.test.ts`) run with the rest of the suite in `pnpm test`.

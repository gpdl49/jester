# Release Save to Jester for Firefox

The **Firefox extension** workflow runs manually on `main`.
**verify** lints and packages the extension without credentials. **sign**
submits its current manifest version through Mozilla Add-ons (AMO) on the
unlisted channel. Mozilla signs the XPI for self-distribution.

## First release

1. Sign in to the [AMO Developer Hub](https://addons.mozilla.org/en-US/developers/).
   Complete the developer agreement if prompted and generate an
   [AMO API credential](https://addons.mozilla.org/en-US/developers/addon/api/key/).
2. Save the credential as `AMO_JWT_ISSUER` and `AMO_JWT_SECRET` in the
   repository's `firefox-amo` Actions environment. Restrict deployments to
   `main`.
3. Run **Firefox extension** with **sign** on `main`.
4. Download the run's **save-to-jester-signed** artifact and extract the
   `.xpi`. In desktop Firefox, open `about:addons` and select
   **Install Add-on From File…** from the gear menu.
5. Sign in to Jester in Firefox and try saving one image and splitting another.
   Confirm the selected images appear in the Jester library.

If AMO review outlasts the workflow, check the submitted version in the
Developer Hub and download the signed XPI there when it becomes available.
Check the submitted version before dispatching again. AMO versions cannot
be replaced in place. For each subsequent release, keep the extension ID
and increase `version` in `extension/firefox/manifest.json` before signing.

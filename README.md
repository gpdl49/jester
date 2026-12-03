# jester

Finds the memes in Immich, moves them to S3, tags them and looks for their
creators with AI, and posts them to Instagram on a schedule. Design and
build contract: [`docs/jester.md` in gpdl49/homestacks](https://github.com/gpdl49/homestacks/blob/main/docs/jester.md)
(copy in [docs/contract.md](docs/contract.md)). Agent conventions:
[AGENTS.md](AGENTS.md).

## Saving from Firefox

The [Save to Jester extension](extension/firefox/README.md) saves an image
from the right-click menu, or splits a stacked image into separate memes
first.

## Local development

```sh
docker compose up -d          # Postgres (jester, jester_test) and MinIO
cp .env.example .env
pnpm install
pnpm db:deploy
pnpm dev                      # http://localhost:3000, signed in as a dev admin
```

`pnpm test` runs unit tests always and database tests when
`TEST_DATABASE_URL` is set (`.env.example` points at `jester_test`).

Without `OPENROUTER_API_KEY`, `IMMICH_API_KEY` or the Instagram credentials
the matching features report `feature_disabled` (503) and stay off.

## Deployment

CI builds `ghcr.io/gpdl49/jester:main`; Flux image automation on Sinkhole
rolls it out to `jester-system` on Centerpoint as two Deployments, `jester`
(web) and `jester-worker` (`JOBS_ENABLED=true`). Manifests live in
gpdl49/homestacks under `clusters/centerpoint/jester-system`.

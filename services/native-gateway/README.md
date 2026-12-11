# Jester native gateway

A small Go sidecar that runs as the `native-gateway` container in the Jester pod
on port 4181, behind `jester-api.vidur.xyz/api`. It checks Zitadel JWT access
tokens from the iOS app (issued to the public `jester-ios` client) and forwards
allowed requests to the app on `127.0.0.1:3000`.

Configuration, both required:

- `JESTER_NATIVE_CLIENT_ID`: the public `jester-ios` client ID.
- `JESTER_NATIVE_HOST`: the native API hostname.

`.github/workflows/native-gateway.yaml` builds the image on pull requests and
publishes `ghcr.io/gpdl49/jester-native-gateway:main-<sha>` from `main`. The
Dockerfile runs `go test ./...` before building. Homestacks pins the published
tag and digest in `clusters/centerpoint/jester-system/flux/install.yaml`.

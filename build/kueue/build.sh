#!/usr/bin/env bash
# Build patched Kueue container image using the host Go build cache.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KUEUE_UPSTREAM="${KUEUE_UPSTREAM:-$(source "$ROOT/patches/kueue/upstream.env"; printf '%s' "$KUEUE_UPSTREAM")}"
TAG="${KUEUE_IMAGE_TAG:-${KUEUE_UPSTREAM}-patched}"
SRC="$ROOT/third_party/kueue"
BASE_IMAGE="${KUEUE_BASE_IMAGE:-gcr.io/distroless/static:nonroot}"

"$ROOT/build/kueue/patch.sh"

docker_arch="$(docker info --format '{{.Architecture}}' 2>/dev/null || uname -m)"
case "$docker_arch" in
  x86_64|amd64) arch="amd64" ;;
  aarch64|arm64) arch="arm64" ;;
  *) echo "unsupported architecture: $docker_arch" >&2; exit 1 ;;
esac

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

echo "Building Kueue binary for linux/$arch..."
(
  cd "$SRC"
  CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build \
    -ldflags="-X 'sigs.k8s.io/kueue/pkg/version.GitVersion=${GIT_TAG:-}' -X 'sigs.k8s.io/kueue/pkg/version.GitCommit=${GIT_COMMIT:-}'" \
    -o "$tmpdir/manager" ./cmd/kueue
)
chmod 0755 "$tmpdir/manager"
mkdir -p "$tmpdir/ko-app"
ln -s /manager "$tmpdir/ko-app/kueue"

cat > "$tmpdir/Dockerfile" <<EOF
FROM ${BASE_IMAGE}
WORKDIR /
USER 65532:65532
ENTRYPOINT ["/manager"]
COPY manager /manager
COPY ko-app /ko-app
EOF

echo "Building Kueue image: kind.local/kueue:$TAG..."
docker build --platform "linux/$arch" \
  -t "kind.local/kueue:$TAG" \
  -t "kind.local/kueue:latest" \
  "$tmpdir"

echo "kind.local/kueue:$TAG" > "$ROOT/.kueue-image.txt"
echo "Built Kueue image: kind.local/kueue:$TAG"

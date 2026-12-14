#!/usr/bin/env bash
# Build patched KubeRay operator container image using the host Go build cache.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KUBERAY_UPSTREAM="${KUBERAY_UPSTREAM:-$(source "$ROOT/patches/kuberay/upstream.env"; printf '%s' "$KUBERAY_UPSTREAM")}"
TAG="${KUBERAY_IMAGE_TAG:-${KUBERAY_UPSTREAM}-patched}"
SRC="$ROOT/third_party/kuberay/ray-operator"
BASE_IMAGE="${KUBERAY_BASE_IMAGE:-gcr.io/distroless/base-debian12:nonroot}"

"$ROOT/build/kuberay/patch.sh"

docker_arch="$(docker info --format '{{.Architecture}}' 2>/dev/null || uname -m)"
case "$docker_arch" in
  x86_64|amd64) arch="amd64" ;;
  aarch64|arm64) arch="arm64" ;;
  *) echo "unsupported architecture: $docker_arch" >&2; exit 1 ;;
esac

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

echo "Building KubeRay operator binary for linux/$arch..."
(
  cd "$SRC"
  CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build \
    -ldflags="-w -s" \
    -o "$tmpdir/manager" main.go
)
chmod 0755 "$tmpdir/manager"
mkdir -p "$tmpdir/ko-app"
ln -s /manager "$tmpdir/ko-app/ray-operator"

cat > "$tmpdir/Dockerfile" <<EOF
FROM ${BASE_IMAGE}
WORKDIR /
USER 65532:65532
ENTRYPOINT ["/manager"]
COPY manager /manager
COPY ko-app /ko-app
EOF

echo "Building KubeRay image: kind.local/kuberay-operator:$TAG..."
docker build --platform "linux/$arch" \
  -t "kind.local/kuberay-operator:$TAG" \
  -t "kind.local/kuberay-operator:latest" \
  "$tmpdir"

echo "kind.local/kuberay-operator:$TAG" > "$ROOT/.kuberay-image.txt"
echo "Built KubeRay image: kind.local/kuberay-operator:$TAG"

#!/usr/bin/env bash
# Build the Ray image for Kind or publish the release variant to GHCR.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
upstream_override="${RAY_UPSTREAM:-}"
source "$root/patches/ray/upstream.env"
export RAY_UPSTREAM="${upstream_override:-$RAY_UPSTREAM}"
export RAY_PYTHON="${RAY_PYTHON:-py313}"
python_digits="${RAY_PYTHON#py}"
export RAY_PYTHON_VERSION="${python_digits:0:1}.${python_digits:1}"
export RAY_PYTHON_TAG="cp$python_digits"
export RAY_VARIANT="${RAY_VARIANT:-}"
export RAY_LOCAL_VERSION="${RAY_LOCAL_VERSION:-}"
tag="${RAY_IMAGE_TAG:-${RAY_UPSTREAM}-patched}"
src="$root/third_party/ray"

case "$RAY_VARIANT" in
  "") export RAY_OS_IMAGE="$RAY_CPU_OS_IMAGE" ;;
  -cu130) export RAY_OS_IMAGE="$RAY_CU130_OS_IMAGE" ;;
  *) echo "unsupported Ray image variant: $RAY_VARIANT" >&2; exit 1 ;;
esac

if [[ "${1:-}" == --push ]]; then
  : "${RAY_PATCH_VERSION:?}"
  export RAY_LOCAL_VERSION="${RAY_LOCAL_VERSION:-${RAY_UPSTREAM}+p${RAY_PATCH_VERSION}}"
  platforms="${RAY_PLATFORMS:-$(jq -er --arg variant "$RAY_VARIANT" '.[] | select(.variant == $variant) | .platforms' "$root/build/ray/image-variants.json")}"
  export RAY_PLATFORMS="$platforms"
  export RAY_IMAGE_TAGS="ghcr.io/simonepri/ray:$tag"
  output=--push
else
  export RAY_IMAGE_TAGS="kind.local/ray:$tag,kind.local/ray:latest"
  output=--load
fi

"$root/build/ray/patch.sh"
git -C "$src" sparse-checkout add \
  /docker/base-deps/Dockerfile /ci/docker/ray-image.Dockerfile \
  /python/requirements_compiled.txt '/python/requirements_compiled_py*.txt' /python/deplocks/base_deps/
RAY_UPSTREAM_COMMIT="$(git -C "$src" rev-parse HEAD)"
if [[ "$RAY_UPSTREAM_COMMIT" != "$(git -C "$src" rev-parse "refs/tags/ray-$RAY_UPSTREAM^{commit}")" ]]; then
  echo "third_party/ray is not at ray-$RAY_UPSTREAM; recreate the sparse checkout" >&2
  exit 1
fi
export RAY_UPSTREAM_COMMIT

wheel_dir="${RAY_WHEEL_DIR:-}"
if [[ -z "$wheel_dir" && "${RAY_INSTALL_WHEEL:-0}" == 1 ]]; then
  "$root/build/ray/build-wheel.sh"
  wheel_dir="$root/dist/ray"
fi

wheel_args=()
if [[ -n "$wheel_dir" ]]; then
  wheel_dir="$(cd "$wheel_dir" && pwd)"
  export RAY_LOCAL_VERSION="${RAY_LOCAL_VERSION:-${RAY_UPSTREAM}+p${RAY_PATCH_VERSION:?}}"
  export RAY_WHEEL_BASE_URL=""
  wheel_args=(--allow "fs.read=$wheel_dir" --set "wheel.contexts.wheels=$wheel_dir")
elif [[ "${1:-}" == --push ]]; then
  export RAY_WHEEL_BASE_URL="${RAY_WHEEL_BASE_URL:-https://github.com/simonepri/elastic-kueue-kuberay-patches/releases/download/ray-v${RAY_PATCH_VERSION}}"
elif [[ -n "${RAY_WHEEL_BASE_URL:-}" ]]; then
  : "${RAY_LOCAL_VERSION:?RAY_LOCAL_VERSION is required when downloading a patched wheel}"
fi

cd "$root"
echo "Building Ray image $tag from $RAY_OS_IMAGE..."
docker buildx bake -f build/ray/docker-bake.hcl "$output" "${wheel_args[@]}" image

if [[ "${1:-}" != --push ]]; then
  echo "kind.local/ray:$tag" > .ray-image.txt
fi

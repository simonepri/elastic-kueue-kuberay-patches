#!/usr/bin/env bash
# Compile the patched raylet and gcs_server inside Ray's manylinux image. Arguments: checkout, cache, output.
# CPP_TESTS lists C++ test files, one per line; their test targets run after the build.

set -euo pipefail

src="$1"
cache="$2"
out="$3"

case "$(uname -m)" in
  x86_64 | amd64) bazel_arch=x86_64 ;;
  aarch64 | arm64) bazel_arch=arm64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

mkdir -p "${HOME:-/tmp/home}"
cd "$src"
version="$(cat .bazelversion)"
bootstrap="$cache/bootstrap/${version}-${bazel_arch}-jdk-21.0.13.1_2"
mkdir -p "$cache/bootstrap"
bash "$(dirname "$0")/bootstrap-bazel.sh" "$version" "$bazel_arch" "$bootstrap"
bazel="$bootstrap/bazel"

# Ray's Bazel rules call python3; the manylinux image ships interpreters under /opt/python only.
if [ -d /opt/python/cp310-cp310/bin ]; then
  export PATH="/opt/python/cp310-cp310/bin:$PATH"
  export RAY_BUILD_ENV=manylinux_py3.10
fi

# The disk and repository caches live apart from the output root so CI can keep only them between runs.
startup=("--server_javabase=$bootstrap/jdk21" "--output_user_root=$cache/bazel-root")
caches=("--disk_cache=$cache/disk" "--repository_cache=$cache/repos")
"$bazel" "${startup[@]}" build --config=ci "${caches[@]}" \
  //src/ray/gcs:gcs_server //src/ray/raylet:raylet

cp -L bazel-bin/src/ray/gcs/gcs_server "$out/gcs_server"
cp -L bazel-bin/src/ray/raylet/raylet "$out/raylet"
chmod 755 "$out/gcs_server" "$out/raylet"

targets=()
for file in ${CPP_TESTS:-}; do
  # An empty result means nothing runs the file, which would otherwise pass unnoticed.
  found="$("$bazel" "${startup[@]}" query "--repository_cache=$cache/repos" \
    "kind('cc_test rule', same_pkg_direct_rdeps($file))")"
  [ -n "$found" ] || { echo "no test target runs $file" >&2; exit 1; }
  mapfile -t -O "${#targets[@]}" targets <<< "$found"
done
if [ "${#targets[@]}" -gt 0 ]; then
  "$bazel" "${startup[@]}" test --config=ci "${caches[@]}" "${targets[@]}"
fi

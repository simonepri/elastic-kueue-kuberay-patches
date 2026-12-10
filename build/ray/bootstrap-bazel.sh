#!/usr/bin/env bash
# Build Bazel against manylinux2014's glibc and cache it with a verified JDK.
set -euo pipefail

version="$1"
arch="$2"
destination="$3"

case "$version" in
  8.8.1) dist_sha256=3c8784ad4f3d2ba6c6b2bbe424849886567ed644c491e9686d666e47efd13744 ;;
  *) echo "No pinned Bazel distribution SHA256 for version $version" >&2; exit 1 ;;
esac

case "$arch" in
  x86_64)
    jdk_arch=x64
    jdk_sha256=bb8a93f9ae6e7a693b2b721e85dbeff26ae1a77447985a8d7afcdd9c7cf6222e
    ;;
  arm64)
    jdk_arch=aarch64
    jdk_sha256=8c72816a6b308842d5ed1f13e5826b69c567da4784f7238d7e800efa71fe54b1
    ;;
  *) echo "unsupported architecture: $arch" >&2; exit 1 ;;
esac

if [ -x "$destination/bazel" ] && [ -x "$destination/jdk21/bin/java" ]; then
  exit 0
fi

work="$(mktemp -d "${destination}.tmp.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/jdk21" "$work/src" "$work/result"
jdk_name="OpenJDK21U-jdk_${jdk_arch}_linux_hotspot_21.0.13.1_2.tar.gz"
curl -fsSL -o "$work/jdk.tar.gz" "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/$jdk_name"
echo "$jdk_sha256  $work/jdk.tar.gz" | sha256sum -c -
tar -xzf "$work/jdk.tar.gz" -C "$work/jdk21" --strip-components=1
dist_url="https://github.com/bazelbuild/bazel/releases/download/${version}/bazel-${version}-dist.zip"
curl -fsSL -o "$work/dist.zip" "$dist_url"
echo "$dist_sha256  $work/dist.zip" | sha256sum -c -
unzip -q "$work/dist.zip" -d "$work/src"

set +u
source /opt/rh/devtoolset-10/enable
set -u
export JAVA_HOME="$work/jdk21"
export PATH="$JAVA_HOME/bin:$PATH"
cd "$work/src"
SECONDS=0
env EMBED_LABEL="$version" EXTRA_BAZEL_ARGS=--tool_java_runtime_version=local_jdk bash ./compile.sh
echo "Bazel bootstrap took ${SECONDS} seconds"
cp output/bazel "$work/result/bazel"
mv "$work/jdk21" "$work/result/jdk21"
export JAVA_HOME="$work/result/jdk21"
mkdir "$work/smoke"
touch "$work/smoke/MODULE.bazel"
cd "$work/smoke"
"$work/result/bazel" --server_javabase="$work/result/jdk21" --output_user_root="$work/smoke-root" info release
"$work/result/bazel" --server_javabase="$work/result/jdk21" --output_user_root="$work/smoke-root" shutdown
mv "$work/result" "$destination"

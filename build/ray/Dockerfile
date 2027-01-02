# syntax=docker/dockerfile:1
# Prepare the Ubuntu base and supply a verified wheel to Ray's upstream image builder.

ARG RAY_OS_IMAGE
FROM ${RAY_OS_IMAGE} AS os
RUN if getent passwd ubuntu >/dev/null; then userdel -r ubuntu; fi

FROM scratch AS wheels

FROM ray-base AS wheel-download
ARG TARGETARCH
ARG RAY_UPSTREAM
ARG RAY_LOCAL_VERSION
ARG RAY_PYTHON_TAG
ARG RAY_WHEEL_BASE_URL

RUN --mount=type=bind,from=wheels,target=/wheels <<'WHEEL'
#!/bin/bash
set -eu
mkdir /tmp/ray-wheel
cd /tmp/ray-wheel
if [ -z "$RAY_LOCAL_VERSION" ]; then
  python -m pip download --no-cache-dir --no-deps --only-binary=:all: "ray==$RAY_UPSTREAM"
  exit 0
fi
case "$TARGETARCH" in
  amd64) arch=x86_64 ;;
  arm64) arch=aarch64 ;;
  *) echo "unsupported architecture: $TARGETARCH" >&2; exit 1 ;;
esac
name="ray-${RAY_LOCAL_VERSION}-${RAY_PYTHON_TAG}-${RAY_PYTHON_TAG}-manylinux2014_${arch}.whl"
if [ -n "$RAY_WHEEL_BASE_URL" ]; then
  for suffix in '' .sha256; do
    wget -nv -O "$name$suffix" "${RAY_WHEEL_BASE_URL%/}/${name//+/%2B}$suffix"
  done
  sha256sum -c "$name.sha256"
else
  (cd /wheels && sha256sum -c "$name.sha256")
  cp "/wheels/$name" .
fi
WHEEL

FROM scratch AS upstream-wheel
COPY --from=wheel-download /tmp/ray-wheel/*.whl /opt/artifacts/

FROM ray-runtime AS image
ARG RAY_LOCAL_VERSION
RUN --mount=type=bind,source=python/ray,target=/tmp/ray-patch <<'PATCH'
set -eu
if [ -z "$RAY_LOCAL_VERSION" ]; then
  cp -R /tmp/ray-patch/. "$(python -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')/ray/"
fi
PATCH

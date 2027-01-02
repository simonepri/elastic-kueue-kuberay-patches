#!/usr/bin/env bash
# Publish a patched Ray image variant to GHCR.
set -euo pipefail

exec "$(dirname "${BASH_SOURCE[0]}")/build.sh" --push

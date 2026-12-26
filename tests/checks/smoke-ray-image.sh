#!/usr/bin/env bash
# Check the Ray runtime and native libraries in the built Ubuntu image.
set -euo pipefail

cat /etc/os-release
source /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 24.04 ]]
glibc="$(ldd --version)"
printf '%s\n' "${glibc%%$'\n'*}"
[[ "$(getconf GNU_LIBC_VERSION)" == 'glibc 2.39' ]]
[[ "$(id -un)" == ray && "$(id -u)" == 1000 && "$HOME" == /home/ray && "$PWD" == /home/ray ]]

python - <<'PYTHON'
import os
import sys
from importlib.metadata import version

import ray
from ray.dashboard.node_agent_proxy import NodeAgentConnector

print(f"Python {sys.version.split()[0]}")
print(f"Ray {ray.__version__}")
print(f"Node agent patch: {NodeAgentConnector.__name__}")
assert sys.version_info[:2] == (3, 13)
assert ray.__version__ == version("ray") == os.environ["EXPECTED_RAY_VERSION"]
PYTHON

if [[ "$RAY_VARIANT" == -cu130 ]]; then
  [[ "$CUDA_VERSION" == 13.0.0 ]]
  echo "CUDA $CUDA_VERSION"
  /sbin/ldconfig -p | awk '
    $1 ~ /^libcudart\.so\.13$/ { print; cudart = 1 }
    $1 ~ /^libcudnn\.so\.9$/ { print; cudnn = 1 }
    END { exit !(cudart && cudnn) }
  '
fi

export RAY_USAGE_STATS_ENABLED=0
ray get-auth-token --generate >/dev/null
ray start --head --num-cpus=1
ray status
ray stop

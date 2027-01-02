#!/usr/bin/env bash
# Run every Python test file that patches/ray adds or changes, against the stock Ray wheel overlaid with the patched
# Python sources. build-binaries.sh runs the C++ ones.
set -euo pipefail

: "${RAY_UPSTREAM:?}" "${RAY_PYTHON:?}"

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$repo/.ray-test"
src="$work/ray"
venv="$work/venv"
# Ray's own locks: the versions its images ship, and the pytest its CI runs.
image_lock="python/deplocks/ray_img/ray_img_$RAY_PYTHON.lock"
test_lock="python/requirements_compiled_py3.${RAY_PYTHON#py3}.txt"

mapfile -t tests < <(sed -n 's|^+++ b/\(python/.*/test_[^/]*\.py\)$|\1|p' "$repo"/patches/ray/*.patch | sort -u)
[ ${#tests[@]} -gt 0 ] || { echo "patches/ray has no Python tests" >&2; exit 1; }

rm -rf "$src" "$venv"
mkdir -p "$src"
git -C "$src" init -q
git -C "$src" remote add origin https://github.com/ray-project/ray.git
git -C "$src" sparse-checkout set --no-cone /pytest.ini /python/ray/ "/$image_lock" "/python/requirements_compiled*"
git -C "$src" fetch -q --depth 1 --filter=blob:none origin tag "ray-$RAY_UPSTREAM"
git -C "$src" checkout -q FETCH_HEAD
for patch in "$repo"/patches/ray/*.patch; do
  git -C "$src" apply --whitespace=nowarn --include='python/*' "$patch"
done

uv venv -q --python "3.${RAY_PYTHON#py3}" "$venv"
sed -nE 's/^(pytest(-asyncio)?==[^ ;]+).*/\1/p' "$src/$test_lock" > "$work/test-requirements.txt"
uv pip install -q --python "$venv/bin/python" "ray[default,data]==$RAY_UPSTREAM" \
  -r "$work/test-requirements.txt" -c "$src/$image_lock"
site="$("$venv/bin/python" -c 'import sysconfig; print(sysconfig.get_path("purelib"))')"
# The wheel leaves the tests out. Its compiled files have other names, so the sources never replace them.
cp -R "$src/python/ray/." "$site/ray/"
# pytest.ini turns on asyncio mode; without it pytest skips the async tests, which the warning filter makes an error.
cp "$src/pytest.ini" "$site/"
export PYTEST_ADDOPTS="-W error::pytest.PytestUnhandledCoroutineWarning"
# Ray authenticates by default and reads ~/.ray/auth_token, so give the tests a token of their own.
RAY_AUTH_TOKEN="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
export RAY_AUTH_TOKEN

status=0
for test in "${tests[@]}"; do
  echo "::group::$test"
  file="$site/${test#python/}"
  # Run each file as a script, as Ray's Bazel rules do: some set RAY_* variables before the first Ray import, which a
  # plain pytest run would miss because the conftest files import Ray first.
  if ! grep -q '__main__' "$file"; then
    echo "$test has no __main__ block, so running it would test nothing" >&2
    status=1
  elif ! RAY_USAGE_STATS_ENABLED=0 "$venv/bin/python" "$file"; then
    echo "FAILED $test" >&2
    status=1
  fi
  echo "::endgroup::"
done
exit "$status"

#!/usr/bin/env bash
#
# lint.sh — actionlint over the workflows (with shellcheck on every run:
# block), shellcheck over scripts/*.sh, and scripts/check-concurrency.sh:
# no workflow loses a run on the default branch to its concurrency group.
#
# Both tools come from the `lint` stage of the Dockerfile: two digest-pinned
# FROM lines that Dependabot bumps. Nothing here or in a workflow names a
# version, so CI and a laptop run the same binaries.
#
#   scripts/lint.sh              lint the repository
#   scripts/lint.sh --self-test  prove each linter fails on a planted defect
#
# It also runs scripts/check-newest-ubuntu.sh: the Ubuntu base image is the
# newest release, LTS or interim, and Dependabot holds none back. And
# scripts/check-newest-releases.sh: every release file the Dockerfile
# downloads, which Dependabot cannot see, is the newest release. And
# scripts/check-version.sh: CMakeLists.txt carries the only version.
# And scripts/check-container-paths.sh: Git Bash on Windows leaves every
# container path alone.
#
# check-concurrency.sh says why: a push run keyed by branch or set to cancel
# is lost when merges land minutes apart.
#
# --self-test copies the workflows and scripts into a temporary directory,
# plants an unquoted expansion in a workflow's run: block, another in a
# script, a `cancel-in-progress: true` and a concurrency group keyed by
# branch, and requires each copy to fail naming the file. The untouched copy
# must pass.

set -euo pipefail
# Git Bash would rewrite the container paths below. The setting goes on the
# docker command alone. See check-container-paths.sh.
docker() { MSYS_NO_PATHCONV=1 command docker "$@"; }
# Git Bash names a temporary folder /tmp/x, which Docker reads as a path
# inside its own machine. Docker gets the Windows form of a folder it mounts.
host_path() {
  if command -v cygpath > /dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}
cd "$(dirname "$0")/.."

IMAGE="$(basename "$PWD" | tr '[:upper:]' '[:lower:]')-lint:latest"
docker build -q --target lint -t "$IMAGE" . > /dev/null

# lint <dir>: both linters over the tree at <dir>, as the calling user so a
# checkout the image's own user cannot read still lints.
lint() {
  local status=0
  "$1/scripts/check-concurrency.sh" > /dev/null || status=1
  docker run --rm --user "$(id -u):$(id -g)" -v "$(host_path "$1")":/repo:ro -w /repo \
    --entrypoint sh "$IMAGE" -c 'actionlint -color && shellcheck scripts/*.sh' || status=1
  return "$status"
}

SELF_TEST_FAILED=0
expect() { # expect <exit> <text> <label> <dir>
  local want="$1" needle="$2" label="$3" code=0 out
  out="$(lint "$4" 2>&1)" || code=$?
  if [ "$code" -eq "$want" ] && grep -qF -- "$needle" <<<"$out"; then
    echo "self-test: ok: $label (exit $code)"
  else
    echo "self-test FAILED: $label: wanted exit $want and '$needle', got exit $code:" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    SELF_TEST_FAILED=1
  fi
}

self_test() {
  local dir
  dir="$(mktemp -d)"
  # shellcheck disable=SC2064 # expand now: the directory name is fixed
  trap "rm -rf '$dir'" EXIT
  mkdir -p "$dir/clean/scripts"
  cp -R .github "$dir/clean/"
  cp scripts/*.sh "$dir/clean/scripts/"
  # actionlint finds its project, and .github/actionlint.yaml, by the
  # repository root.
  git init -q "$dir/clean"
  cp -R "$dir/clean" "$dir/workflow"
  cp -R "$dir/clean" "$dir/script"
  cp -R "$dir/clean" "$dir/cancel"
  cp -R "$dir/clean" "$dir/branch"
  sed 's/^  cancel-in-progress: .*/  cancel-in-progress: true/' .github/workflows/ci.yml \
    > "$dir/cancel/.github/workflows/ci.yml"
  # shellcheck disable=SC2016 # the planted group is literal text
  sed 's/^  group: .*/  group: ${{ github.workflow }}-${{ github.ref }}/' .github/workflows/ci.yml \
    > "$dir/branch/.github/workflows/ci.yml"
  cat > "$dir/workflow/.github/workflows/planted.yml" <<'YAML'
name: planted
on: push
permissions: {}
jobs:
  planted:
    runs-on: ubuntu-latest
    steps:
      - run: rm -rf $PLANTED/*
YAML
  # shellcheck disable=SC2016 # the planted script is literal text
  printf '#!/bin/sh\nrm -rf $1/*\n' > "$dir/script/scripts/planted.sh"
  chmod -R go+rX "$dir"

  expect 0 "" "the real workflows and scripts pass" "$dir/clean"
  expect 1 "planted.yml" "actionlint fails a workflow run: block with an unquoted expansion" "$dir/workflow"
  expect 1 "scripts/planted.sh" "shellcheck fails a script with an unquoted expansion" "$dir/script"
  expect 1 "ci.yml sets cancel-in-progress: true" "a workflow that cancels runs on the default branch fails" "$dir/cancel"
  expect 1 "ci.yml keys its concurrency group without github.sha" "a push workflow keyed by branch fails" "$dir/branch"
  if [ "$SELF_TEST_FAILED" -eq 0 ]; then
    echo "self-test: all four planted defects were caught by file; the real tree passes"
  fi
  return "$SELF_TEST_FAILED"
}

if [ "${1:-}" = --self-test ]; then
  self_test
  ./scripts/check-concurrency.sh --self-test
  ./scripts/check-container-paths.sh --self-test
  ./scripts/check-newest-ubuntu.sh --self-test
  ./scripts/check-newest-releases.sh --self-test
  ./scripts/check-version.sh --self-test
else
  lint "$PWD"
  echo "actionlint and shellcheck pass"
  ./scripts/check-container-paths.sh
  ./scripts/check-version.sh
  ./scripts/check-newest-ubuntu.sh
  ./scripts/check-newest-releases.sh
fi

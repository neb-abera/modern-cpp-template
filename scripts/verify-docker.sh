#!/usr/bin/env bash
#
# verify-docker.sh — run the full verification suite (scripts/verify.sh)
# inside the project's Docker toolchain image instead of on the host, so
# results do not depend on locally installed compilers, CMake or clang-format.
#
# The source tree is mounted read-only and copied to a container-local
# directory before building, so the host checkout is never modified and no
# root-owned build artifacts are left behind.

set -eu
# Git Bash would rewrite the container paths below. The setting goes on the
# docker command alone. See check-container-paths.sh.
docker() { MSYS_NO_PATHCONV=1 command docker "$@"; }

cd "$(dirname "$0")/.."

# Image/container names derive from the checkout directory, so projects
# generated from this template need no edits here.
NAME="$(basename "$PWD" | tr '[:upper:]' '[:lower:]')"
IMAGE="$NAME:latest"
CONTAINER="$NAME-verify"

echo "== Building toolchain image $IMAGE (cached after the first run) =="
docker build -t "$IMAGE" .

echo
echo "== Running verification in container $CONTAINER =="
docker rm -f "$CONTAINER" 2> /dev/null || true
# --security-opt seccomp: Docker's default seccomp profile plus one syscall
# argument. ThreadSanitizer needs a fixed virtual-address layout; when the
# kernel's mmap randomisation hands it an incompatible one (seen on Azure's
# 6.17 kernel) it calls personality(ADDR_NO_RANDOMIZE) and re-execs itself
# with ASLR off. Docker's default profile allows personality() with only a
# handful of values, not that one, so the call fails and the TSan check dies
# before its first test with "FATAL: ThreadSanitizer: encountered an
# incompatible memory layout but was unable to disable ASLR (perhaps
# sandboxing is enabled?)". scripts/tsan-seccomp.json is the default profile
# (github.com/moby/profiles, seccomp/v0.2.3) with ADDR_NO_RANDOMIZE allowed
# and nothing else loosened; CI's tsan job passes the same file.
#
# GITHUB_REPOSITORY: check-template-parity.sh asks git for this repository's
# name. In a worktree .git is a file naming a host path the container does
# not have, so git fails there and the name is passed in from the host.
#
# The Docker client opens the seccomp profile itself, so on Git Bash it
# needs the Windows form of the path. Only Git Bash has pwd -W.
HERE="$(pwd -W 2> /dev/null || pwd)"
REPO_SLUG=$(git remote get-url origin 2> /dev/null \
  | sed -E 's#^(https://github\.com/|git@github\.com:)##; s#\.git$##' || true)
docker run --rm --name "$CONTAINER" -v "$PWD":/src:ro -e GITHUB_REPOSITORY="$REPO_SLUG" \
  --security-opt seccomp="$HERE/scripts/tsan-seccomp.json" "$IMAGE" bash -c '
  set -eu
  cp -r /src "$HOME/project"
  cd "$HOME/project"
  rm -rf build
  ./scripts/verify.sh
'

#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds ryoku-shell inside a Void Linux container and puts the binary in
# dist/bin/, so the host needs only podman (or docker) and the run-time
# libraries, not Zig or any -devel package. Runs the unit tests first.
# Usage: scripts/container-build.sh   (run on the host, from anywhere)
# Set RYOKU_BASE_IMAGE to use another base image. Set RYOKU_SKIP_TESTS=1 to
# build without running the tests (only to get past a test that fails because
# of the container, never to ship a real failure).
set -eu

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
image_name=ryoku-shell-build
output_dir=$repo_root/dist

# Prints the container tool to use: podman when it is installed, else docker.
find_engine() {
	if command -v podman >/dev/null 2>&1; then
		echo podman
	elif command -v docker >/dev/null 2>&1; then
		echo docker
	else
		echo "FAIL: install podman or docker first" >&2
		exit 1
	fi
}

# Prints the Void image whose C library matches the host's, because a binary
# built against glibc does not run on musl and the other way round.
pick_base_image() {
	if [ -n "${RYOKU_BASE_IMAGE:-}" ]; then
		echo "$RYOKU_BASE_IMAGE"
	elif ldd --version 2>&1 | grep -qi musl; then
		echo ghcr.io/void-linux/void-musl:latest
	else
		echo ghcr.io/void-linux/void-glibc:latest
	fi
}

# Prints the extra `run` options for engine $1. Docker runs as root inside
# and would leave root-owned files in dist/, so it runs as the host user;
# rootless podman already maps the container's root to the host user.
user_options() {
	if [ "$1" = docker ]; then
		echo "--user $(id -u):$(id -g)"
	fi
}

engine=$(find_engine)
base_image=$(pick_base_image)

echo "Preparing the build image from $base_image (slow only the first time)"
"$engine" build --tag "$image_name" --build-arg "BASE_IMAGE=$base_image" \
	--file "$repo_root/container/Containerfile" "$script_dir"

mkdir -p "$output_dir"
echo "Testing and building inside the container"
# The repo is mounted read-only and copied, so the build never writes into
# the host's checkout; only dist/ is writable.
# shellcheck disable=SC2046,SC2016  # user_options splits into words; $RYOKU_SKIP_TESTS expands inside the container
"$engine" run --rm $(user_options "$engine") \
	--env HOME=/tmp \
	--env "RYOKU_SKIP_TESTS=${RYOKU_SKIP_TESTS:-0}" \
	--volume "$repo_root:/src:ro" \
	--volume "$output_dir:/out" \
	"$image_name" \
	sh -c 'set -eu
		cp -R /src /tmp/build
		cd /tmp/build
		rm -rf .zig-cache zig-out dist
		if [ "$RYOKU_SKIP_TESTS" = 1 ]; then
			echo "Skipping the unit tests (RYOKU_SKIP_TESTS=1)"
		else
			zig build test
		fi
		zig build -Doptimize=ReleaseSafe --prefix /out'

echo "Built $output_dir/bin/ryoku-shell"
echo "Install it with: install -Dm755 '$output_dir/bin/ryoku-shell' ~/.local/bin/ryoku-shell"

#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Install the pinned official Zig toolchain inside the repo (.toolchain/) and
# put `zig` on PATH.
set -eu

zig_version=0.17.1
zig_url=https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz
zig_sha256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a

# Found from the script's own location, so it works from any current directory.
project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
toolchain_dir=$project_dir/.toolchain
install_dir=$toolchain_dir/zig-$zig_version
zig_link=/usr/local/bin/zig
download_dir=

remove_download_dir() {
	if [ -n "$download_dir" ]; then
		rm -rf "$download_dir"
	fi
}

download_and_unpack() {
	mkdir -p "$toolchain_dir"
	download_dir=$(mktemp -d "$toolchain_dir/download.XXXXXX")
	tarball=$download_dir/zig.tar.xz

	echo "Downloading Zig $zig_version"
	curl -fsSL --retry 3 -o "$tarball" "$zig_url"

	# `set -e` stops the script here if the checksum does not match.
	echo "$zig_sha256  $tarball" | sha256sum -c -

	# Unpack beside the final place and rename at the end, so an interrupted
	# run never leaves a half-filled install directory behind.
	mkdir "$download_dir/unpacked"
	tar -xJf "$tarball" -C "$download_dir/unpacked" --strip-components=1
	rm "$tarball"
	rm -rf "$install_dir"
	mv "$download_dir/unpacked" "$install_dir"
}

if command -v zig >/dev/null 2>&1 && [ "$(zig version)" = "$zig_version" ]; then
	echo "Zig $zig_version is already installed"
	exit 0
fi

trap remove_download_dir EXIT
# Turn signals into a normal exit so the EXIT trap still cleans up.
trap 'exit 1' HUP INT TERM

# After a container rebuild the repo survives but the link does not, so only
# download when the toolchain itself is missing.
if [ ! -x "$install_dir/zig" ]; then
	download_and_unpack
fi

ln -sfn "$install_dir/zig" "$zig_link"
echo "Zig $("$zig_link" version) installed at $install_dir"

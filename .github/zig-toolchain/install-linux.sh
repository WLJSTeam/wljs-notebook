#!/bin/sh
# Invoked from the extracted makeself archive.
set -eu
system=$1
version=$2
case "$system:$(uname -m)" in
    Linux-ARM64:aarch64|Linux-x86-64:x86_64) ;;
    *) echo "This installer is for $system." >&2; exit 1 ;;
esac
if [ "$(id -u)" != 0 ]; then
    echo "Run the installer with sudo to install under /opt/wljs/zig." >&2
    exit 1
fi

root=/opt/wljs/zig
umask 022
install -d "$root"
# Serialize upgrades and activate only after the whole distribution is in place.
exec 9>"$root/.install.lock"
flock -x 9
release="$system-$version"
work=$(mktemp -d "$root/.install.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
if [ ! -d "$root/$release" ]; then
    cp -R payload "$work/$release"
    chmod 755 "$work/$release"
    mv "$work/$release" "$root/$release"
fi
ln -s "$release" "$work/current"
mv -Tf "$work/current" "$root/$system"
echo "Installed Zig at $root/$system/zig"

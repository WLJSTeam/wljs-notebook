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

# makeself passes arguments after "--" to this script. Unattended installs opt in explicitly.
if [ "${3:-}" != --add-to-path ]; then
    [ -t 0 ] && [ -t 1 ] || exit 0
    printf 'Make zig available in the terminal via /usr/local/bin/zig? [y/N] '
    read -r answer || exit 0
    case "$answer" in y|Y|yes|YES) ;; *) exit 0 ;; esac
fi

link=/usr/local/bin/zig
existing=$(command -v zig || true)
if [ -n "$existing" ]; then
    echo "Keeping the existing zig command at $existing."
elif [ -e "$link" ] || [ -L "$link" ]; then
    echo "Keeping the existing entry at $link."
else
    install -d /usr/local/bin
    ln -sT "$root/$system/zig" "$link"
    echo "Created $link"
fi

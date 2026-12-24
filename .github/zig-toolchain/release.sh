#!/usr/bin/env bash
set -euo pipefail

tag="zig-toolchain-$ZIG_VERSION"
title="Zig $ZIG_VERSION installers"
notes=.github/zig-toolchain/release-notes.md
files=()
for platform in MacOSX-ARM64.dmg MacOSX-x86-64.dmg Windows-x86-64.exe Linux-ARM64.run Linux-x86-64.run; do
    file="out/zig-$ZIG_VERSION-$platform"
    test -s "$file" || { echo "Missing installer: $file" >&2; exit 1; }
    files+=("$file")
done
if ! release=$(gh release view "$tag" --json isDraft,isImmutable,targetCommitish,databaseId); then
    gh release create "$tag" "${files[@]}" --draft --latest=false --target "$GITHUB_SHA" --title "$title" --notes-file "$notes"
    exit
fi
if jq -e '.isImmutable' <<< "$release" >/dev/null; then
    echo "GitHub has marked $tag immutable. Its assets cannot be replaced." >&2
    exit 1
fi
if jq -e '.isDraft' <<< "$release" >/dev/null; then
    jq -e --arg sha "$GITHUB_SHA" '.targetCommitish == $sha' <<< "$release" >/dev/null || {
        echo "The existing draft targets a different commit." >&2; exit 1;
    }
elif [[ "$OVERWRITE_PUBLISHED" != true ]]; then
    echo "$tag is published. Select Overwrite published release to replace its installers." >&2
    exit 1
fi

# Stage every upload before replacing a live download. Keep its old bytes until
# GitHub has promoted the replacement. Stable temporary names let a retry recover.
staging=$(mktemp -d out/.upload.XXXXXXXX)
trap 'rm -rf "$staging"' EXIT
for file in "${files[@]}"; do ln "$file" "$staging/${file##*/}.incoming"; done
gh release upload "$tag" "$staging"/* --clobber
repo='repos/{owner}/{repo}/releases'
release_id=$(jq -r '.databaseId' <<< "$release")
assets=$(gh api --paginate --slurp "$repo/$release_id/assets?per_page=100")
asset_id() { jq -r --arg name "$1" '.[][] | select(.name == $name) | .id' <<< "$assets"; }
rename_asset() { gh api --silent -X PATCH "$repo/assets/$1" -f "name=$2"; }
delete_asset() { gh api --silent -X DELETE "$repo/assets/$1"; }

for file in "${files[@]}"; do
    name=${file##*/}
    incoming=$(asset_id "$name.incoming")
    test -n "$incoming"
    current=$(asset_id "$name")
    previous=$(asset_id "$name.previous")
    if [[ -n "$current" ]]; then
        if [[ -n "$previous" ]]; then delete_asset "$previous"; fi
        rename_asset "$current" "$name.previous"
        previous=$current
    fi
    if ! rename_asset "$incoming" "$name"; then
        if [[ -n "$previous" ]]; then rename_asset "$previous" "$name"; fi
        exit 1
    fi
    if [[ -n "$previous" ]]; then delete_asset "$previous"; fi
done

gh release edit "$tag" --latest=false --title "$title" --notes-file "$notes"
# Retire only old names belonging to the five toolchains just replaced.
for file in "${files[@]}"; do
    legacy="wljs-${file##*/}"
    old=$(asset_id "$legacy")
    if [[ -n "$old" ]]; then delete_asset "$old"; fi
    if [[ "$legacy" == *.dmg ]]; then
        old=$(asset_id "${legacy%.dmg}.pkg")
        if [[ -n "$old" ]]; then delete_asset "$old"; fi
    fi
done

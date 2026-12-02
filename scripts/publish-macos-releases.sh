#!/bin/bash
set -euo pipefail

: "${GH_REPO:?Set GH_REPO to the GitHub repository}"
cd "${1:?Pass the directory containing the macOS packages}"

already_published() {
    local tag=$1 commit=$2
    local archive="MSvn-macOS-arm64-${commit:0:7}.zip"
    local legacy_archive="MSvn-macOS-arm64-$commit.zip"
    local url tag_commit
    url=$(gh release view "$tag" --json isDraft,assets,url --jq "
        def has_package(\$names; \$archive):
            (\$names | index(\$archive)) != null and
            (\$names | index(\$archive + \".sha256\")) != null;
        select(.isDraft == false)
        | [.assets[] | select(.state == \"uploaded\") | .name] as \$names
        | select(has_package(\$names; \"$archive\") or has_package(\$names; \"$legacy_archive\"))
        | .url" 2>/dev/null) || return 1
    [[ -n "$url" ]] || return 1
    tag_commit=$(gh api "repos/$GH_REPO/git/ref/tags/$tag" --jq '.object.sha') || return 1
    [[ "$tag_commit" == "$commit" ]] || return 1
    printf 'Already published %s\n' "$url"
}

publish_package() (
    local path=$1 commit=$2 tag="build-$2"
    local archive=${path##*/}
    local checksum tag_commit
    cd "${path%/*}" || return 1
    checksum=$(shasum -a 256 "$archive") || return 1
    if [[ "$checksum" != "$(cat "$archive.sha256")" ]]; then
        printf 'Checksum verification failed for %s\n' "$archive" >&2
        return 1
    fi

    tag_commit=$(gh api "repos/$GH_REPO/git/matching-refs/tags/$tag" \
        --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha") || return 1
    if [[ -n "$tag_commit" && "$tag_commit" != "$commit" ]]; then
        printf 'Tag %s points to %s, expected %s\n' "$tag" "$tag_commit" "$commit" >&2
        return 1
    fi
    if [[ -n "$tag_commit" ]] && already_published "$tag" "$commit"; then
        return 0
    fi

    if gh release create "$tag" "$archive" "$archive.sha256" \
        --target "$commit" --title "MSvn build ${commit:0:7}" \
        --prerelease --latest=false --notes-file - <<NOTES
Development build for commit [\`${commit:0:7}\`](https://github.com/$GH_REPO/commit/$commit).

Requires Apple silicon and macOS 27.2 or later. The ZIP includes MSvn and its Finder extension. The app uses ad hoc signing for testing.

Use the accompanying SHA-256 file to verify the ZIP download.
NOTES
    then
        return 0
    fi

    # Another run may have published this commit while this run was preparing it.
    already_published "$tag" "$commit"
)

shopt -s nullglob
archives=(*/MSvn-macOS-arm64-*.zip ./MSvn-macOS-arm64-*.zip)
if ((${#archives[@]} == 0)); then
    printf 'No macOS ZIP packages were found\n' >&2
    exit 1
fi

failed=0
for path in "${archives[@]}"; do
    archive=${path##*/}
    commit=${path%/*}
    if [[ "$commit" == . ]]; then
        commit=${archive#MSvn-macOS-arm64-}
        commit=${commit%.zip}
        expected_archive="MSvn-macOS-arm64-$commit.zip"
    else
        expected_archive="MSvn-macOS-arm64-${commit:0:7}.zip"
    fi
    if [[ ! "$commit" =~ ^[0-9a-f]{40}$ || "$archive" != "$expected_archive" ]] ||
        ! publish_package "$path" "$commit"; then
        printf 'Could not publish %s\n' "$path" >&2
        failed=1
    fi
done
exit "$failed"

#!/usr/bin/env bash
# Tag an uploaded revision and create a GitHub pre-release for it.
#
# Usage: github-release.sh <assets dir>
#
# Environment:
#   SNAP_NAME   e.g. openvino-toolkit-2604
#   BASE        2404 or 2604, the Ubuntu base this branch builds for
#   VERSION     snap version, e.g. 2026.5.1
#   REVISION    amd64 store revision that was uploaded
#   TRACK       store track the revision was released to (<track>/edge)
#   GH_TOKEN    token with contents: write
#
# The tag is <version>-amd64-rev<revision>-<base>. The release is named
# <version>-<base>-<n> (n counts releases of this version for this base) and
# is a pre-release: it is on edge only. The release notification workflow
# makes it a full release once the revision is on latest/stable.
#
# Every *.snap in the assets dir is attached with a .sha256.
set -euo pipefail

assets_dir="$1"
: "${SNAP_NAME:?}" "${BASE:?}" "${VERSION:?}" "${REVISION:?}" "${TRACK:=latest}"

case "$BASE" in
  2404) other_base=2604 core=core24 other_core=core26 ;;
  2604) other_base=2404 core=core26 other_core=core24 ;;
  *) echo "::error::BASE must be 2404 or 2604, not '${BASE}'" >&2; exit 1 ;;
esac
other_snap="${SNAP_NAME%-"$BASE"}-${other_base}"
repo="${GITHUB_REPOSITORY:?}"
server="${GITHUB_SERVER_URL:-https://github.com}"

tag="${VERSION}-amd64-rev${REVISION}-${BASE}"

# Revision of a tag: <version>-amd64-rev<N>[-<base>].
rev_of() { local t="${1%-[0-9][0-9]04}"; echo "${t##*-rev}"; }

# Tags of this base. Tags made before the base suffix are core24 builds.
base_tags() {
  git tag -l "*-amd64-rev*-${BASE}"
  if [ "$BASE" = 2404 ]; then
    git tag -l '*-amd64-rev*' | grep -vE -- '-[0-9]{4}$' || true
  fi
}

if git ls-remote --exit-code --tags origin "refs/tags/${tag}" >/dev/null; then
  echo "Tag ${tag} already exists in the remote repo."
else
  git config --local user.email "action@github.com"
  git config --local user.name "GitHub Action"
  git tag -a "$tag" -m "${SNAP_NAME} revision ${REVISION} (amd64)"
  git push origin "$tag"
fi

if gh release view "$tag" >/dev/null 2>&1; then
  echo "Release for ${tag} already exists. Doing nothing."
  exit 0
fi

# Previous tag of this base with a lower revision, for the changelog.
prev=""
while read -r t; do
  [ -n "$t" ] || continue
  r="$(rev_of "$t")"
  if [[ "$r" =~ ^[0-9]+$ ]] && [ "$r" -lt "$REVISION" ]; then echo "$r $t"; fi
done < <(base_tags) | sort -n | tail -1 | cut -d' ' -f2 > prev-tag
prev="$(cat prev-tag)"; rm -f prev-tag

n="$(gh api --paginate "repos/${repo}/releases" --jq '.[].name' \
  | grep -c -- "^${VERSION}-${BASE}-[0-9]*$" || true)"
name="${VERSION}-${BASE}-${n}"

# Newest release of the same version built for the other base.
other_tag="$(gh api --paginate "repos/${repo}/releases" --jq '.[].tag_name' \
  | grep -E -- "^${VERSION//./\\.}-amd64-rev[0-9]+-${other_base}$" \
  | while read -r t; do echo "$(rev_of "$t") $t"; done \
  | sort -n | tail -1 | cut -d' ' -f2 || true)"

notes="$(mktemp)"
{
  echo "${SNAP_NAME} ${VERSION} (${core}), amd64 store revision ${REVISION}, released to ${TRACK}/edge."
  echo
  echo "Upstream: [OpenVINO ${VERSION}](https://github.com/openvinotoolkit/openvino/releases/tag/${VERSION})"
  if [ -n "$other_tag" ]; then
    echo
    echo "${other_core} build of this version (${other_snap}): [${other_tag}](${server}/${repo}/releases/tag/${other_tag})"
  fi
  echo
  echo "## Assets"
  echo
  for f in "$assets_dir"/*.snap; do
    echo "- \`$(basename "$f")\`"
  done
  echo
} > "$notes"

files=()
for f in "$assets_dir"/*.snap; do
  (cd "$assets_dir" && sha256sum "$(basename "$f")" > "$(basename "$f").sha256")
  files+=("$f" "$f.sha256")
done

# The generated notes (PR list and full changelog link) are appended to the
# notes file. The release notification counts the PRs in them.
gh release create "$tag" "${files[@]}" \
  --title "$name" \
  --prerelease \
  --latest=false \
  --notes-file "$notes" \
  --generate-notes \
  ${prev:+--notes-start-tag "$prev"}
echo "Created pre-release ${name} for ${tag}${prev:+ (changes since ${prev})}"

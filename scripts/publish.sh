#!/bin/bash
# Runs the tests, bumps the app version the way `virmator publish` does, then pushes the branch and
# a `v<version>` tag. The pushed tag makes GitHub Actions build the app and publish a release.
#
# The version lives in Resources/Info.plist. If no `v<version>` tag exists for it yet, it is
# released as it is. Otherwise it is bumped by the largest `[major]`, `[minor]`, or `[patch]` commit
# title since the last version tag, and you are asked for a version when there is none.
set -euo pipefail
cd "$(dirname "$0")/.."

plist=Resources/Info.plist

if [[ -n "$(git status --porcelain)" ]]; then
    echo "Git changes exist, cannot publish. Commit or stash the changes." >&2
    exit 1
fi

git fetch --tags --quiet origin

function isTagged() {
    git rev-parse --quiet --verify "refs/tags/v$1" >/dev/null
}

latestTag="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)"
bump=""
# Every title is checked, even when no bump is needed, so a disallowed tag such as `[wip]` aborts.
while read -r title; do
    if [[ "$title" =~ ^\[([^]]+)\] ]]; then
        case "${BASH_REMATCH[1]}" in
            major) bump="major" ;;
            minor) [[ "$bump" == major ]] || bump="minor" ;;
            patch) [[ -n "$bump" ]] || bump="patch" ;;
            dev) ;;
            *)
                echo "${BASH_REMATCH[1]} version tag not allowed: $title" >&2
                exit 1
                ;;
        esac
    fi
done < <(git log --first-parent --format=%s "${latestTag:+$latestTag..}HEAD")

version="$(plutil -extract CFBundleShortVersionString raw "$plist")"

if isTagged "$version" && [[ -n "$latestTag" ]]; then
    IFS=. read -r major minor patch <<<"${latestTag#v}"
    case "$bump" in
        major) version="$((major + 1)).0.0" ;;
        minor) version="$major.$((minor + 1)).0" ;;
        patch) version="$major.$minor.$((patch + 1))" ;;
    esac
fi
while ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || isTagged "$version"; do
    read -rp "Failed to automatically determine next publish version. Please enter one: " version
done

swift test

pushedRef="$(git for-each-ref --contains HEAD --count=1 --format='%(refname)' refs/remotes/)"
echo "Publishing version $version..."
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
if [[ -n "$(git status --porcelain)" ]]; then
    # Amending a commit that is already pushed would need a force push.
    if [[ -n "$pushedRef" ]]; then
        git commit --all --message "[dev] v$version"
    else
        git commit --all --amend --no-edit
    fi
fi
# Creates the tag only on the remote, so a rejected push leaves no local tag to block a rerun.
git push --atomic origin HEAD "HEAD:refs/tags/v$version"
git fetch --tags --quiet origin

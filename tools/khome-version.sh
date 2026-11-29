#!/usr/bin/env bash
# khome's own version, separate from the KOReader engine version (tools/describe.sh).
#
#   tools/khome-version.sh          1.2.0            on the tag v1.2.0
#                                   1.2.0-5-gabc1234 five commits after it
#                                   1.3.0-dev-gabc1234  when khome.version is ahead of
#                                                    the newest tag (or there is none)
#   tools/khome-version.sh --repo   owner/name of the GitHub repo releases come from
#   tools/khome-version.sh --check-tag v1.2.0   exit 1 unless khome.version says 1.2.0
#
# khome tags look like v1.2.0; upstream KOReader's look like v2026.07, and are ignored here.
set -eo pipefail
cd "$(dirname "$0")/.."

# shellcheck source=/dev/null
source ./khome.version

if [[ "$1" == --repo ]]; then
    if [[ -n "${KHOME_RELEASE_REPO}" ]]; then
        echo "${KHOME_RELEASE_REPO}"
    elif [[ -n "${GITHUB_REPOSITORY}" ]]; then
        echo "${GITHUB_REPOSITORY}"
    else
        url="$(git config --get remote.origin.url 2>/dev/null || true)"
        repo="$(sed -E 's#^(git@|https://)github\.com[:/]##; s#\.git$##' <<<"${url}")"
        [[ "${repo}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || repo="OWNER/khome"
        echo "${repo}"
    fi
    exit 0
fi

if [[ "$1" == --check-tag ]]; then
    if [[ "$2" != "v${KHOME_VERSION}" ]]; then
        echo "Tag $2 does not match khome.version (${KHOME_VERSION}). Update khome.version, commit, and tag again." 1>&2
        exit 1
    fi
    exit 0
fi

sha="$(git rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"
if described="$(git describe --tags --match='v[0-9].[0-9]*' --match='v[0-9][0-9].[0-9]*' HEAD 2>/dev/null)"; then
    tag="${described%%-*}"
    if [[ "${tag}" == "v${KHOME_VERSION}" ]]; then
        echo "${described#v}"
        exit 0
    fi
fi
# khome.version is ahead of the newest tag: a build on the way to that version.
echo "${KHOME_VERSION}-dev-g${sha}"

#!/usr/bin/env bash
# Render kickstart/fedora-kde.ks into kickstart/build/fedora-kde.cfg with the
# real password hash and repo URL. The output is gitignored; never commit it.
#
#   REPO_URL=...       defaults to the 'origin' remote of this repo
#   PASSWORD_HASH=...  defaults to prompting via mkpasswd (yescrypt)
set -euo pipefail
cd "$(dirname "$0")"

repo_url="${REPO_URL:-$(git -C .. remote get-url origin 2>/dev/null || true)}"
if [ -z "$repo_url" ]; then
    echo "No 'origin' remote: set REPO_URL=<git url reachable without auth>" >&2
    exit 1
fi

hash="${PASSWORD_HASH:-}"
if [ -z "$hash" ]; then
    if command -v mkpasswd >/dev/null; then
        hash="$(mkpasswd -m yescrypt)"
    else
        hash="$(openssl passwd -6)"
    fi
fi

mkdir -p build
umask 077
sed -e "s|REPLACE_WITH_HASH|${hash}|" \
    -e "s|REPLACE_WITH_GIT_URL|${repo_url}|" \
    fedora-kde.ks > build/fedora-kde.cfg

if grep -q REPLACE_WITH_ build/fedora-kde.cfg; then
    echo "placeholder left in build/fedora-kde.cfg" >&2
    exit 1
fi
echo "wrote kickstart/build/fedora-kde.cfg (repo: $repo_url)"

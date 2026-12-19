#!/bin/bash
# Installs the JetBrains Toolbox App once. Toolbox then updates itself and
# installs the IDEs (see the README checklist). Nothing happens if it exists.
set -euo pipefail
toolbox="$HOME/.local/share/JetBrains/Toolbox/bin/jetbrains-toolbox"
[ -x "$toolbox" ] && exit 0

api='https://data.services.jetbrains.com/products/releases?code=TBA&latest=true&type=release'
read -r url sum_url < <(curl -fsSL "$api" | python3 -c '
import json, sys
d = json.load(sys.stdin)["TBA"][0]["downloads"]["linux"]
print(d["link"], d["checksumLink"])')

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
echo "Downloading $url"
curl -fsSL -o "$tmp/toolbox.tar.gz" "$url"
expected="$(curl -fsSL "$sum_url" | awk '{print $1}')"
actual="$(sha256sum "$tmp/toolbox.tar.gz" | awk '{print $1}')"
[ "$expected" = "$actual" ] || { echo "Toolbox checksum mismatch" >&2; exit 1; }

# The archive's binary copies itself to ~/.local/share/JetBrains/Toolbox on
# first start, so unpack it somewhere that outlives this script.
dir="$HOME/.cache/jetbrains-toolbox-installer"
rm -rf "$dir"; mkdir -p "$dir"
tar -xzf "$tmp/toolbox.tar.gz" -C "$dir" --strip-components=1
bin="$(find "$dir" -name jetbrains-toolbox -type f -perm -u+x | head -1)"
[ -n "$bin" ] || { echo "jetbrains-toolbox binary not found in archive" >&2; exit 1; }

if [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; then
    echo "Starting JetBrains Toolbox for its first-run setup"
    nohup "$bin" >/dev/null 2>&1 &
else
    echo "No graphical session: start $bin once from the desktop to finish the install"
fi

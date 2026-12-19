#!/bin/bash
# Installs Claude Code (native build) once. It updates itself afterwards.
# Nothing happens if it exists. Sign in by running `claude`.
set -euo pipefail
[ -x "$HOME/.local/bin/claude" ] && exit 0
echo "Installing Claude Code"
curl -fsSL https://claude.ai/install.sh | bash

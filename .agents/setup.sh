#!/usr/bin/env bash
set -euo pipefail

sed -i '/case \$- in/,/esac/d' ~/.bashrc 2>/dev/null || true
LINE='export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:$PATH"'
grep -qxF "$LINE" ~/.bashrc || echo "$LINE" >> ~/.bashrc
export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:$PATH"

if ! command -v mise >/dev/null 2>&1; then
  curl -fsSL https://mise.run | sh
fi

mise settings set idiomatic_version_file_enable_tools ruby,node,bun
mise use -g ruby@4.0.7

bundle check >/dev/null 2>&1 || bundle install --jobs=4
bundle exec rake compile

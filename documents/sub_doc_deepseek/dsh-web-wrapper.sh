#!/usr/bin/env bash
set -euo pipefail

# 加载 nvm
export NVM_DIR="$HOME/.nvm"
# shellcheck source=/dev/null
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"

# 如果希望固定某个版本，取消下面这行注释并改成你的版本
# nvm use 24 >/dev/null

exec dsh web --no-open --host 127.0.0.1 --port 3080
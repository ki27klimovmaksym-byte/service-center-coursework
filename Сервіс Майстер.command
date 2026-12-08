#!/bin/zsh
set -eu
cd -- "${0:A:h}"
export PATH="/opt/homebrew/bin:/opt/homebrew/opt/openjdk@11/bin:$HOME/.docker/bin:$PATH"
if ! docker info >/dev/null 2>&1; then
    open -a Docker
    docker desktop start --timeout 120
fi
exec make desktop

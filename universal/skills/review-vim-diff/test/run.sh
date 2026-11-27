#!/usr/bin/env bash
# Build the test image and run the end-to-end test in a throwaway container:
# no network, the skill mounted read-only, a non-root user, a tmpfs home.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
skill=$(dirname "$here")
image=review-vim-diff-test
docker build -q -t "$image" "$here" >/dev/null
docker run --rm --network none --memory 2g --memory-swap 2g \
	--user "$(id -u):$(id -g)" --tmpfs /tmp:exec,mode=1777 -e HOME=/tmp/home \
	-v "$skill:/skill:ro" "$image" \
	bash -c 'mkdir -p "$HOME" && bash /skill/test/e2e.sh'

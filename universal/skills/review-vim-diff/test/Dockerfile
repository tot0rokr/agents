FROM ubuntu:24.04
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      git vim neovim tmux jq nodejs procps ca-certificates ncurses-term \
 && rm -rf /var/lib/apt/lists/*

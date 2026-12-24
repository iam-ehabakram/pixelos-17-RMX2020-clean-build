#!/usr/bin/env bash
# Android host dependencies for Ubuntu 24.04 GitHub runners.
# Union of the PixelOS/RMX2020 Buildkite package list (openjdk-21, pyelftools,
# libgl1-mesa-dev, ...) and the staged CI template's packages.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends \
  bc bison build-essential ca-certificates ccache curl flex fontconfig g++-multilib gcc-multilib \
  git git-lfs gnupg gperf imagemagick lib32readline-dev lib32z1-dev \
  libc6-dev-i386 libelf-dev libgl1-mesa-dev liblz4-tool libncurses-dev \
  libsdl1.2-dev libssl-dev libx11-dev libxml2 libxml2-utils lzop \
  openjdk-21-jdk-headless openssl patchelf perl pngcrush p7zip-full pigz \
  python3 python3-pyelftools python3-venv python-is-python3 rsync schedtool \
  squashfs-tools util-linux xsltproc zip unzip zlib1g-dev zstd \
  >/dev/null
sudo apt-get clean

mkdir -p "$HOME/bin"
curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo"
chmod +x "$HOME/bin/repo"

git config --global user.name "iam-ehabakram"
git config --global user.email "ehabakram2010@gmail.com"
git config --global color.ui false
# Some manifests use ssh://git@github.com/... remotes; fetch every GitHub remote over HTTPS.
git config --global url."https://github.com/".insteadOf "ssh://git@github.com/"
git config --global --add url."https://github.com/".insteadOf "git@github.com:"
git config --global http.postBuffer 524288000
git lfs install --skip-repo

sudo sysctl -qw fs.inotify.max_user_watches=524288 || true
ulimit -n 65535 || true
java -version
free -h
nproc
df -h

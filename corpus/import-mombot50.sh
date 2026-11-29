#!/usr/bin/env bash
# Re-runnable import of Mombot 5.0.x into corpus/scripts/mombot50/ from a plain git clone.
#   corpus/import-mombot50.sh CLONE_DIR
# CLONE_DIR: `git -c core.hooksPath=/dev/null clone https://github.com/TW2002/mombot CLONE_DIR`,
# checked out at the pinned commit below. The clone is untrusted data: this script only copies
# tracked blobs out of it (git ls-files + cp); nothing from it is executed. Bytes are untouched.
# Pack root = the upstream `mombot5.0/` directory (so `source/include/...` is where the scripts'
# `include "source\include\x"` lines expect it, relative to the Scripts dir).
set -euo pipefail
export LC_ALL=C
PIN=764a9029b4b6f662b69937a7d3182d722535d45a
clone=$(cd "${1:?usage: $0 CLONE_DIR}" && pwd)
repo=$(cd "$(dirname "$0")/.." && pwd)
dest="$repo/corpus/scripts/mombot50"
[ "$(git -C "$clone" rev-parse HEAD)" = "$PIN" ] || { echo "clone is not at $PIN" >&2; exit 1; }
rm -rf "$dest"; mkdir -p "$dest/_root"
# tracked files under mombot5.0/, minus: installer/packaging tools (source/Installer, MakeBot,
# MakeMSI, CompileMSI.cmd, *.lnk, *.sln), binaries (*.wav *.jpg), release artifacts (Release/),
# generated wiki (momwiki-includes/), recovery scratch (.recovery_*), repo plumbing (.gitignore,
# publish/sync scripts).
git -C "$clone" ls-files -z -- mombot5.0 | while IFS= read -r -d '' f; do
  r=${f#mombot5.0/}
  case "$r" in
    .recovery_work/*|.recovery_sample/*|Release/*|momwiki-includes/*|.gitignore|Mombot.sln) continue;;
    publish-mombot.sh|sync-live.sh|page.wav) continue;;
    # stray source fragment, hidden by the repo's *.o ignore rule and not referenced by any script
    source/modes/cashing/wsst.t.o) continue;;
    source/Installer/*|source/MakeBot/*|source/MakeMSI/*|source/CompileMSI.cmd|source/MakeMSI.exe.lnk|source/source.sln|source/page.wav) continue;;
  esac
  mkdir -p "$dest/$(dirname "$r")"
  cp --no-preserve=mode,ownership,timestamps "$clone/$f" "$dest/$r"
done
# repo-root licence and README (the README name would collide with mombot5.0/readme.md on
# case-insensitive file systems, hence _root/)
cp --no-preserve=mode,ownership,timestamps "$clone/LICENSE" "$clone/README.md" "$dest/_root/"
chmod -R u+rwX,go+rX,go-w "$dest"
echo "mombot50: $(find "$dest" -type f | wc -l) files"

#!/bin/sh
# Installs Peek: one program in ~/.local/bin, and a note that teaches Claude Code to use it.
# Nothing else is changed. To remove it: rm ~/.local/bin/peek and rm -r ~/.peek ~/.claude/skills/peek
set -eu
FROM="${PEEK_FROM:-https://github.com/LevNyyon/peek/releases/download/v__VERSION__}"
SUM_PEEK="__SUM_PEEK__"
SUM_SKILL="__SUM_SKILL__"

if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then echo "Peek needs a Mac with Apple silicon (M1 or newer)."; exit 1; fi
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 15 ]; then echo "Peek needs macOS 15 or newer."; exit 1; fi

dir="$HOME/.local/bin"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "$FROM/peek-macos-arm64" -o "$tmp/peek"
curl -fsSL "$FROM/SKILL.md" -o "$tmp/SKILL.md"
# This installer came from one place and the files from another: the checksums below are how it knows they are the right ones.
if [ "$(shasum -a 256 "$tmp/peek" | cut -d' ' -f1)" != "$SUM_PEEK" ] || [ "$(shasum -a 256 "$tmp/SKILL.md" | cut -d' ' -f1)" != "$SUM_SKILL" ]; then
  echo "The download does not match its checksum. Nothing was installed."; exit 1
fi
chmod +x "$tmp/peek"
mkdir -p "$dir"
if [ -x "$dir/peek" ] && [ -S "$HOME/.peek/main.sock" ]; then "$dir/peek" quit >/dev/null 2>&1 || true; fi   # an older one that is running
mv "$tmp/peek" "$dir/peek"

if [ -d "$HOME/.claude" ]; then
  mkdir -p "$HOME/.claude/skills/peek"
  mv "$tmp/SKILL.md" "$HOME/.claude/skills/peek/SKILL.md"
  taught="Claude Code knows it from its next session."
else
  taught="Tell your agent: run 'peek help'."
fi

case ":$PATH:" in
  *":$dir:"*) ;;
  *) printf '\n# Peek\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$HOME/.zshrc"; echo "Added ~/.local/bin to your PATH in ~/.zshrc. Open a new terminal window for it to count." ;;
esac

"$dir/peek" status
echo "Peek is installed. $taught"
echo "Try it: peek open example.com && peek see"

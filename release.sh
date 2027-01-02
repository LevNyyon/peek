#!/bin/sh
# Makes dist/: the page and the installer for peek.nyyon.com, the program and SKILL.md for the GitHub release.
# Run ./check.sh first.
set -e
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
VERSION=0.5.4
blood build peek.main -o ./peek
rm -rf dist && mkdir dist
cp -R 06-page/. dist/ && rm -f dist/CONTEXT.md
cp 04-install/SKILL.md dist/
cp peek dist/peek-macos-arm64
sed -e "s/__VERSION__/$VERSION/" -e "s/__SUM_PEEK__/$(shasum -a 256 dist/peek-macos-arm64 | cut -d' ' -f1)/" -e "s/__SUM_SKILL__/$(shasum -a 256 dist/SKILL.md | cut -d' ' -f1)/" 04-install/install.sh > dist/install.sh
ls -l dist

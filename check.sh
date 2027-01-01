#!/bin/sh
# The one command that says whether this can be trusted. Stops at the first failure.
set -e
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
blood check
blood lint
blood test
blood build peek.main -o ./peek
node 05-proof/proof.mjs

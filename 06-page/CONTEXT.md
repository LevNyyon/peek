# 06 The page

**In:** what the program really does (`peek help`, `05-proof` results, `05-proof/bench.mjs` numbers).
**Does:** `index.html` is the page at peek.nyyon.com. Everything shown in it is drawn in HTML from real commands and real answers.
`wrangler.jsonc` serves `../dist` from that address.
**Out:** `../release.sh` copies this folder into `dist/` beside the installer.
**Checked by:** opening it at desktop and phone width. Every number on it must match a fresh run of `05-proof/bench.mjs`, and it
may promise nothing that `AGENTS.md` does not.

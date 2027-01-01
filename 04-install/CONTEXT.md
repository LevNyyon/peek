# 04 Install

**In:** the built program and the files here.
**Does:** `install.sh` is what a person runs (`curl -fsSL https://peek.nyyon.com/install.sh | sh`): it checks the Mac, downloads the
program, checks it against its checksum, puts it in `~/.local/bin`, and gives Claude Code the note `SKILL.md`. Any other agent learns
it from `peek help`. `../release.sh` puts the program, its checksum, these two files and the page into `dist/`.
**Out:** `dist/`. The page and `install.sh` go to peek.nyyon.com; the program and `SKILL.md` go to the GitHub release.
The installer carries the checksums of both, so the two come from different places and one cannot vouch for itself.
**Checked by:** running the installer against `dist/` served on this computer, into an empty home folder (`PEEK_FROM`, `HOME`).

The program is not signed with an Apple developer certificate. A download through `curl` runs without a warning; a download through
a web browser would be stopped by macOS, so the page offers only the `curl` line.

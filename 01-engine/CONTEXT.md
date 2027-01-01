# 01 The engine

**In:** calls from `02-commands/commands.blood` (the `extern service Web` list there is the whole contract).
**Does:** `webkit.m` is the one door to WebKit and to the socket at `~/.peek/<profile>.sock`. It keeps the tabs, the hidden window,
the real mouse and key presses, downloads, file choosers, page messages, and the notes of what happened by itself.
**Out:** numbers and plain text. Never a decision, never a cookie value.
**Checked by:** `05-proof/proof.mjs`. There are no unit tests here: it is only true if a real page reacts.

Things that look odd and are on purpose: the window is parked far off screen instead of closed (a closed window freezes pages);
the first `peek` command starts the browser, and it closes itself after half an hour without a command unless a person is looking.

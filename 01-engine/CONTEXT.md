# 01 The engine

**In:** calls from `02-commands/commands.blood` (the `extern service Web` list there is the whole contract).
**Does:** `webkit.m` is the one door to WebKit and to the socket at `~/.peek/<profile>.sock`. It keeps the tabs, the hidden window,
the real mouse and key presses, downloads, file choosers, page messages, and the notes of what happened by itself.
**Out:** numbers and plain text. Never a decision, never a cookie value.
**Checked by:** `05-proof/proof.mjs`. There are no unit tests here: it is only true if a real page reacts.

Learned on the first real site (2027-01-02): WebKit takes Backspace outside a field as "go back a page", so that is switched
off; a key goes to the page first and only one the page leaves alone reaches the menus, as in any browser; macOS hands a menu's
action to the window a person is typing in, which the window out of sight never is, so the Edit menu's items go to the hub and
it passes them to whatever has the cursor. Copy, cut and paste use the person's own clipboard.

Things that look odd and are on purpose: the window is parked far off screen instead of closed (a closed window freezes pages);
the first `peek` command starts the browser, and it closes itself after half an hour without a command unless a person is looking.

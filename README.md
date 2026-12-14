# Novrin Memory Guard

Keeps a Novrin PC answering when memory runs short. It watches memory pressure, pauses background
work before the desktop stalls, tells you which apps use the most memory (with a way to close one),
and keeps a log so any slowdown can be explained later. It runs as your own user, never as root,
and never closes an app on its own: systemd-oomd stays the last resort.

Work in progress: version 1.0.0 is being built. See `docs/design.md`.

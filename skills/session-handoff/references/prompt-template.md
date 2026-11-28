# Paste-ready prompt template

The reply ends with one fenced block built from this template, at most 8 lines:

```
Read <path>. In flight: <...> Next: <...> First command: <...>
```

- `<path>` is the only variable: the note's `--out` path, else its default path.
- `In flight` comes only from the note's "In flight right now" section; `Next` and `First command`
  only from "First steps for the next session". Copy, do not re-derive: a slot filled from memory
  is the transcript-summary failure the note exists to avoid.
- `First command` is read-only (a status, list or read). A git write there would run unreviewed in a
  session that knows nothing, so never use one; if step 1 is a write, give the read that precedes it.
- Empty section: write `none` in that slot.

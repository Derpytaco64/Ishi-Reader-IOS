# API fixtures

Real responses from a live Ishi-Read server, **scrubbed**. They exist so the `Codable` models can
be asserted against the shapes the server actually returns, rather than against shapes inferred
from reading `ApiService.kt`. With no Mac in the loop this is the cheapest high-value verification
available: it catches the most likely class of silent failure (a model that compiles, decodes
nothing useful, and fails only on a device) without any device time at all.

## These are not raw captures

The raw responses are never committed. This repository is public, and the live endpoints return:

- `/api/auth/users` — every account on the instance, with ids and avatar URLs
- `/api/books` — the owner's entire library (504 books), with titles, authors and file sizes
- Readium manifest URLs — base64-encoded **filesystem paths** on the owner's server

`Tools/scrub-fixtures.mjs` replaces all of that with deterministic synthetic values while keeping
what the tests need: keys, types, nullability, envelope structure, and array shapes. Pseudonyms
are hash-derived, so they are stable between runs and referentially consistent — a user id in
`me.json` still matches the same user in `auth_users.json`.

## Regenerating

```sh
# Capture to a directory OUTSIDE the repository, then scrub into Tests/Fixtures.
node Tools/scrub-fixtures.mjs /path/to/raw-captures Tests/Fixtures
```

Afterwards, re-run the leak check before committing: grep the output for your own hostname,
usernames and book titles. The scrubber has missed things twice — once because a rule was keyed on
`url` and the Readium manifest used `href`, and once because a URL was percent-encoded inside
another string and so invisible to the host rule.

## Coverage and its limits

Captured as a low-privilege guest, which shapes what is here:

- `settings_*` and `admin_users` are **403 bodies**, not success payloads. Useful for error
  decoding; useless for the success shapes, which still need writing from `ApiService.kt`.
- Most annotation endpoints returned **empty collections** (`{"items":[]}`). The envelope is
  confirmed; the per-item shape is not. Treat `Note`, `Highlight` and `Bookmark` element decoding
  as unverified until a fixture with real items exists.
- `comic_reading_progression.json` and `userdata_position.json` **do** carry populated structures,
  so locator and comic-chapter decoding are genuinely exercised.

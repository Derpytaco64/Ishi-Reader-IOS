#!/usr/bin/env node
// Turns raw captures from a live Ishi-Read server into committable test fixtures.
//
// The raw captures stay OUT of this repo: /api/auth/users returns every account on the instance,
// /api/books returns the owner's whole library, and Readium manifest URLs embed base64-encoded
// filesystem paths. This repo is public, so none of that can be committed. What the fixtures
// preserve is the only thing the tests need -- the SHAPE: keys, types, nullability, envelopes.
//
// Pseudonyms are derived by hashing the original value, so they are stable across runs and
// referentially consistent: a user id in me.json still matches that user in auth_users.json.
//
// Usage: node Tools/scrub-fixtures.mjs <raw-dir> <out-dir>

import { readFileSync, writeFileSync, readdirSync, mkdirSync } from "node:fs";
import { createHash } from "node:crypto";
import { join, basename } from "node:path";

const [rawDir, outDir] = process.argv.slice(2);
if (!rawDir || !outDir) {
  console.error("usage: node Tools/scrub-fixtures.mjs <raw-dir> <out-dir>");
  process.exit(1);
}
mkdirSync(outDir, { recursive: true });

const hex = (s, n) => createHash("sha256").update(String(s)).digest("hex").slice(0, n);
const h = (s, mod) => parseInt(hex(s, 8), 16) % mod;

const fakeUuid = (s) => [hex(s, 8), hex(s + "a", 4), "4" + hex(s + "b", 3), "8" + hex(s + "c", 3), hex(s + "d", 12)].join("-");
const fakeUser = (s) => "user" + (h(s, 900) + 100);
const fakePerson = (s) => "Test User " + (h(s, 26) + 1);
const fakeTitle = (s) => "Sample Book " + (h(s, 900) + 100);
const fakeAuthor = (s) => "Sample Author " + (h(s, 26) + 1);
const fakeSeries = (s) => "Sample Series " + (h(s, 26) + 1);

// Keys whose string values identify a person, a book, or a path on the owner's disk.
const RULES = {
  id: (v) => (/^[0-9a-f-]{36}$/i.test(v) ? fakeUuid(v) : fakeUser(v)),
  userId: (v) => fakeUuid(v),
  username: (v) => fakeUser(v),
  name: (v) => fakePerson(v),
  title: (v) => fakeTitle(v),
  subtitle: (v) => fakeTitle(v),
  author: (v) => fakeAuthor(v),
  publisher: (v) => "Sample Publisher " + (h(v, 9) + 1),
  subject: (v) => "Sample Subject " + (h(v, 9) + 1),
  description: () => "Synthetic description retained only to preserve the field's type.",
  isbn: (v) => "978" + String(h(v, 1000000000)).padStart(9, "0"),
  asin: (v) => "B0" + hex(v, 8).toUpperCase(),
  uuid: (v) => fakeUuid(v),
  cover: (v) => "/api/covers/" + hex(v, 16) + ".jpg",
  avatarUrl: (v) => "/api/users/" + hex(v, 12) + "/avatar?v=1",
  // /api/books returns url as "/read/manifest/<percent-encoded absolute manifest URL>", so the
  // owner's hostname and a base64 filesystem path are buried inside one encoded string.
  url: (v) => "/read/manifest/" + encodeURIComponent("https://readium.example.test/webpub/" + hex(v, 24) + "/manifest.json"),
  href: (v) => {
    if (/^https?:/i.test(v)) return v; // absolute URLs are handled by sanitize() below
    const ext = (String(v).match(/\.[A-Za-z0-9]+$/) || [""])[0];
    return ext ? "sample-" + hex(v, 8) + ext : v;
  },
};

function scrub(node, key) {
  if (Array.isArray(node)) return node.map((v) => scrub(v, key));
  if (node && typeof node === "object") {
    const out = {};
    for (const [k, v] of Object.entries(node)) out[k] = scrub(v, k);
    return out;
  }
  if (typeof node === "string" && RULES[key]) return RULES[key](node);
  return node;
}

// Free-text fields that can identify a library.
function scrubBook(b) {
  if (Array.isArray(b.tags)) b.tags = b.tags.map((_, i) => "tag-" + (i + 1));
  if (Array.isArray(b.narrators)) b.narrators = b.narrators.map(fakePerson);
  if (b.series && typeof b.series === "object" && typeof b.series.name === "string") {
    b.series.name = fakeSeries(b.series.name);
  }
  return b;
}

// Hosts that are genuinely public spec or vendor endpoints and say nothing about the owner.
const PUBLIC_HOSTS = ["readium.org", "anilist.co", "github.com", "www.w3.org", "example.test", "readium.example.test"];

// Last line of defence, applied to the serialised JSON. Key-based rules only catch shapes we
// anticipated -- the Readium manifest's links[].href carried the real hostname and a base64
// filesystem path straight through the first run. This catches such values wherever they sit.
function sanitize(text) {
  let out = text.replace(/https?:\/\/([A-Za-z0-9.-]+)(:\d+)?/g, (match, host) =>
    PUBLIC_HOSTS.includes(host) ? match : "https://readium.example.test"
  );
  out = out.replace(/\/webpub\/[A-Za-z0-9+/=_-]{16,}/g, (m) => "/webpub/" + hex(m, 24));
  return out;
}

let written = 0;
for (const file of readdirSync(rawDir).filter((f) => f.endsWith(".json"))) {
  const name = basename(file, ".json");
  let data;
  try {
    data = JSON.parse(readFileSync(join(rawDir, file), "utf8"));
  } catch {
    console.warn("  skip " + name + " (not JSON)");
    continue;
  }

  // 504 real books is both a privacy problem and pointless bulk. Keep a representative handful:
  // the shapes that differ are what the decoder has to survive.
  if (name === "books" && Array.isArray(data.books)) {
    const all = data.books;
    const nulls = (b) => Object.values(b).filter((v) => v === null).length;
    const picks = [
      all.find((b) => !b.isAudiobook && b.rendition !== "Comic"),
      all.find((b) => b.isAudiobook),
      all.find((b) => b.rendition === "Comic"),
      all.find((b) => b.series),
      all.find((b) => b.lastReadAt),
      all.slice().sort((a, b) => nulls(b) - nulls(a))[0],
    ].filter(Boolean);
    const seen = new Set();
    data = { books: picks.filter((b) => !seen.has(b.url) && seen.add(b.url)) };
  }

  const scrubbed = scrub(data, null);
  if (Array.isArray(scrubbed.books)) scrubbed.books = scrubbed.books.map(scrubBook);

  writeFileSync(join(outDir, name + ".json"), sanitize(JSON.stringify(scrubbed, null, 2)) + "\n");
  written++;
}
console.log("wrote " + written + " fixtures to " + outDir);

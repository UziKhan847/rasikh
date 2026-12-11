/// <reference path="../pb_data/types.d.ts" />
// Qiraah Arabiyyah — Hifz marks: sharing routes, the stale-write guard,
// account deletion and pruning. Schema and rules: pb_migrations/.

// ── share codes ──────────────────────────────────────────────────────────

// The owner creates a share code for a listener or a checker, and how long
// the book stays shared with whoever joins by it: `days` from joining, or
// until a set end (`until`, ISO); neither, until the owner stops it.
routerAdd("POST", "/api/hifz/invites", (e) => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const body = e.requestInfo().body;
  const book = u.book($app, String(body.book || ""));
  if (book.getString("owner") !== e.auth.id) {
    throw new ForbiddenError("Only the book's owner can invite.");
  }
  const role = body.role === "checker" ? "checker" : "listener";
  const code = $security.randomStringWithAlphabet(8, u.ALPHABET);
  const expires = new Date(Date.now() + 7 * 24 * 3600 * 1000);
  const inv = new Record($app.findCollectionByNameOrId("invites"));
  inv.set("book", book.id);
  inv.set("role", role);
  inv.set("code_hash", $security.sha256(code));
  inv.set("expires", u.pbTime(expires));
  inv.set("max_uses", 20);
  inv.set("uses", 0);
  const until = u.endFrom(body.until);
  const days = until ? 0 : Math.max(0, Math.min(3650, parseInt(body.days, 10) || 0));
  inv.set("share_days", days);
  if (until) inv.set("share_until", u.pbTime(until));
  $app.save(inv);
  return e.json(200, {
    code: code, role: role, expires: expires.toISOString(),
    days: days, until: until ? until.toISOString() : null,
  });
}, $apis.requireAuth());

// Anyone signed in redeems a code: they join the book in the code's role.
routerAdd("POST", "/api/hifz/invites/accept", (e) => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const code = String(e.requestInfo().body.code || "")
    .toUpperCase().replace(/[^A-Z0-9]/g, "");
  let inv;
  try {
    inv = $app.findFirstRecordByData("invites", "code_hash", $security.sha256(code));
  } catch (_) {
    throw new BadRequestError("That code isn't valid.");
  }
  const expired = new Date(inv.getDateTime("expires").string().replace(" ", "T")) < new Date();
  if (expired || inv.getInt("uses") >= inv.getInt("max_uses")) {
    throw new BadRequestError("That code isn't valid.");
  }
  const bookId = inv.getString("book");
  const uid = e.auth.id;
  // Someone the owner removed, or whose time ran out, doesn't come back by
  // the code they came with: only by a new one.
  if (u.jsonList(inv, "blocked").includes(uid)) {
    throw new BadRequestError("That code isn't valid.");
  }
  // Their end: the code's own (not one already past), or so many days from
  // now, or none.
  const set = u.isoOf(inv, "share_until");
  if (set && new Date(set) <= new Date()) {
    throw new BadRequestError("That code isn't valid.");
  }
  const days = inv.getInt("share_days");
  const until = set ? new Date(set) : days > 0 ? new Date(Date.now() + days * 24 * 3600 * 1000) : null;
  $app.runInTransaction((tx) => {
    const book = tx.findRecordById("books", bookId);
    const i = tx.findRecordById("invites", inv.id);
    const joined = u.jsonList(i, "joined");
    if (u.isMember(book, uid)) {
      // In already, by this code: nothing changes (it can't start their
      // time again). A new code from the owner sets it again.
      if (joined.includes(uid)) return;
    } else {
      const field = i.getString("role") === "checker" ? "checkers" : "listeners";
      book.set(field, u.list(book, field).concat([uid]));
      tx.save(book);
    }
    if (book.getString("owner") !== uid) u.setTerm(tx, bookId, uid, until);
    i.set("uses", i.getInt("uses") + 1);
    if (!joined.includes(uid)) i.set("joined", joined.concat([uid]));
    tx.save(i);
  });
  return e.json(200, { book: bookId });
}, $apis.requireAuth());

// ── members ──────────────────────────────────────────────────────────────

// Who is in a book, for its members: each with their name and end (`until`,
// ISO; null: none). Usernames (what one signs in with): the owner sees
// everyone's; the others see the owner's and their own.
routerAdd("GET", "/api/hifz/books/{id}/members", (e) => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const book = u.book($app, e.request.pathValue("id"));
  if (!u.isMember(book, e.auth.id)) throw new NotFoundError("No such book.");
  const owner = book.getString("owner") === e.auth.id;
  const out = [];
  const add = (id, role) => {
    try {
      const r = $app.findRecordById("users", id);
      out.push({
        id: r.id,
        username: owner || role === "owner" || r.id === e.auth.id ? r.getString("username") : "",
        displayName: r.getString("displayName"),
        role: role,
        until: role === "owner" ? null : u.termOf($app, book.id, id),
      });
    } catch (_) {}
  };
  add(book.getString("owner"), "owner");
  for (const id of u.list(book, "listeners")) add(id, "listener");
  for (const id of u.list(book, "checkers")) add(id, "checker");
  return e.json(200, { members: out });
}, $apis.requireAuth());

// The owner removes a member.
routerAdd("POST", "/api/hifz/books/{id}/remove", (e) => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const book = u.book($app, e.request.pathValue("id"));
  if (book.getString("owner") !== e.auth.id) {
    throw new ForbiddenError("Only the book's owner can remove members.");
  }
  const who = String(e.requestInfo().body.user || "");
  u.dropMember($app, book, who);
  u.blockFromCodes($app, book.id, who);
  return e.json(200, { ok: true });
}, $apis.requireAuth());

// The owner changes how long a member stays: `until` (ISO), or null for no
// end.
routerAdd("POST", "/api/hifz/books/{id}/term", (e) => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const book = u.book($app, e.request.pathValue("id"));
  if (book.getString("owner") !== e.auth.id) {
    throw new ForbiddenError("Only the book's owner can change this.");
  }
  const body = e.requestInfo().body;
  const who = String(body.user || "");
  if (who === e.auth.id || !u.isMember(book, who)) {
    throw new BadRequestError("Not a member.");
  }
  const until = u.endFrom(body.until);
  u.setTerm($app, book.id, who, until);
  return e.json(200, { until: until ? until.toISOString() : null });
}, $apis.requireAuth());

// A member leaves.
routerAdd("POST", "/api/hifz/books/{id}/leave", (e) => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const book = u.book($app, e.request.pathValue("id"));
  if (!u.isMember(book, e.auth.id)) throw new NotFoundError("No such book.");
  u.dropMember($app, book, e.auth.id);
  return e.json(200, { ok: true });
}, $apis.requireAuth());

// ── last writer wins ─────────────────────────────────────────────────────

// Refuse a write older than the stored copy (the app then pulls the newer
// one), and pull clocks that run far ahead back to the server's time.
onRecordUpdateRequest((e) => {
  const incoming = e.record.getInt("client_updated");
  const stored = e.record.original().getInt("client_updated");
  if (incoming < stored) {
    throw new ApiError(409, "A newer copy exists.", {});
  }
  const now = Date.now();
  if (incoming > now + 5 * 60 * 1000) e.record.set("client_updated", now);
  e.next();
}, "books", "sessions", "marks", "mark_fixes", "mark_comments", "mark_links",
   "mark_reps", "profile_state");

onRecordCreateRequest((e) => {
  const now = Date.now();
  if (e.record.getInt("client_updated") > now + 5 * 60 * 1000) {
    e.record.set("client_updated", now);
  }
  e.next();
}, "books", "sessions", "marks", "mark_fixes", "mark_comments", "mark_links",
   "mark_reps", "profile_state");

// ── account deletion ─────────────────────────────────────────────────────

// Their own books go with them (books.owner cascades). What they wrote in
// other people's books belongs to those reciters' records: it stays, without
// their name.
onRecordDelete((e) => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const uid = e.record.id;
  const shared = e.app.findRecordsByFilter(
    "books", "listeners.id ?= {:u} || checkers.id ?= {:u}", "", 0, 0, { u: uid });
  for (const b of shared) {
    b.set("listeners", u.list(b, "listeners").filter((x) => x !== uid));
    b.set("checkers", u.list(b, "checkers").filter((x) => x !== uid));
    e.app.save(b);
  }
  const authored = [
    ["sessions", "created_by", "listener_name"],
    ["marks", "author", "author_name"],
    ["mark_fixes", "fixed_by", "fixed_by_name"],
    ["mark_comments", "author", "author_name"],
    ["mark_links", "author", ""],
    ["mark_reps", "author", ""],
  ];
  for (const [coll, field, nameField] of authored) {
    const rows = e.app.findRecordsByFilter(
      coll, `${field} = {:u} && book.owner != {:u}`, "", 0, 0, { u: uid });
    for (const r of rows) {
      r.set(field, "");
      if (nameField && coll !== "sessions") r.set(nameField, "Deleted user");
      e.app.save(r);
    }
  }
  e.next();
}, "users");

// ── housekeeping ─────────────────────────────────────────────────────────

// Nightly: tombstones older than 90 days (every device has seen them by
// then) and expired share codes.
cronAdd("hifz_prune", "30 3 * * *", () => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const cutoff = u.pbTime(new Date(Date.now() - 90 * 24 * 3600 * 1000));
  for (const coll of u.DATA) {
    const rows = $app.findRecordsByFilter(
      coll, "deleted = true && updated < {:t}", "", 1000, 0, { t: cutoff });
    for (const r of rows) $app.delete(r);
  }
  const old = $app.findRecordsByFilter(
    "invites", "expires < {:t}", "", 1000, 0, { t: u.pbTime(new Date()) });
  for (const r of old) $app.delete(r);
});

// Every 10 minutes: members whose share has ended leave the book.
cronAdd("hifz_share_ends", "*/10 * * * *", () => {
  const u = require(`${__hooks}/hifz_utils.js`);
  const ended = $app.findRecordsByFilter(
    "share_terms", "until != '' && until < {:t}", "", 500, 0, { t: u.pbTime(new Date()) });
  for (const t of ended) {
    let book;
    try {
      book = $app.findRecordById("books", t.getString("book"));
    } catch (_) {
      $app.delete(t); // the book's gone
      continue;
    }
    try {
      u.dropMember($app, book, t.getString("user"));
      u.blockFromCodes($app, book.id, t.getString("user"));
    } catch (err) {
      console.log("hifz_share_ends:", book.id, err);
    }
  }
});

// A profile's own rows: a few keys, not a store for anything at all.
onRecordCreateRequest((e) => {
  const owner = e.record.getString("owner");
  const n = e.app.countRecords("profile_state", $dbx.hashExp({ owner: owner }));
  if (n >= 32) throw new BadRequestError("Too many.");
  e.next();
}, "profile_state");

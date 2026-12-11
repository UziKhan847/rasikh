// Shared helpers for hifz.pb.js. PocketBase runs each hook handler in its own
// context, so handlers load this with require() instead of closing over it.

module.exports = {
  // No 0/O, 1/I: codes are read aloud and typed.
  ALPHABET: "ABCDEFGHJKLMNPQRSTUVWXYZ23456789",
  DATA: ["sessions", "marks", "mark_fixes", "mark_comments", "mark_links", "mark_reps"],

  /** A Go []string as a JS array. */
  list(record, field) {
    const raw = record.getStringSlice(field);
    const out = [];
    for (let i = 0; i < raw.length; i++) out.push(raw[i]);
    return out;
  },

  /** The book named in the URL, or 404. */
  book(app, id) {
    try {
      return app.findRecordById("books", id);
    } catch (_) {
      throw new NotFoundError("No such book.");
    }
  },

  isMember(book, uid) {
    return book.getString("owner") === uid ||
      this.list(book, "listeners").includes(uid) ||
      this.list(book, "checkers").includes(uid);
  },

  /** PocketBase datetime text for a JS Date. */
  pbTime(d) {
    return d.toISOString().replace("T", " ");
  },

  /** A record's date field as ISO text, or null when empty. */
  isoOf(record, field) {
    const t = record.getDateTime(field).string();
    return t ? new Date(t.replace(" ", "T")).toISOString() : null;
  },

  /**
   * A requested end (ISO text) as a Date: null for none; a bad, past or
   * over-ten-years one refused.
   */
  endFrom(value) {
    if (value === null || value === undefined || value === "") return null;
    const d = new Date(String(value));
    const max = Date.now() + 3660 * 24 * 3600 * 1000;
    if (isNaN(d.getTime()) || d.getTime() <= Date.now() || d.getTime() > max) {
      throw new BadRequestError("That end date isn't valid.");
    }
    return d;
  },

  /** [uid]'s end in [bookId] (ISO text), or null: none. */
  termOf(app, bookId, uid) {
    try {
      const r = app.findFirstRecordByFilter(
        "share_terms", "book = {:b} && user = {:u}", { b: bookId, u: uid });
      return this.isoOf(r, "until");
    } catch (_) {
      return null;
    }
  },

  /** Sets [uid]'s end in [bookId] (a Date, or null: none). */
  setTerm(app, bookId, uid, until) {
    let r;
    try {
      r = app.findFirstRecordByFilter(
        "share_terms", "book = {:b} && user = {:u}", { b: bookId, u: uid });
    } catch (_) {
      if (until === null) return;
      r = new Record(app.findCollectionByNameOrId("share_terms"));
      r.set("book", bookId);
      r.set("user", uid);
    }
    if (until === null) {
      app.delete(r);
      return;
    }
    r.set("until", this.pbTime(until));
    app.save(r);
  },

  /** A JSON list field as a JS array of strings ([] when empty). */
  jsonList(record, field) {
    const raw = record.getString(field);
    if (!raw) return [];
    try {
      const v = JSON.parse(raw);
      return Array.isArray(v) ? v.map(String) : [];
    } catch (_) {
      return [];
    }
  },

  /** [uid] can't join [bookId] again by any code they joined it by. */
  blockFromCodes(app, bookId, uid) {
    const codes = app.findRecordsByFilter("invites", "book = {:b}", "", 0, 0, { b: bookId });
    for (const i of codes) {
      if (!this.jsonList(i, "joined").includes(uid)) continue;
      const blocked = this.jsonList(i, "blocked");
      if (blocked.includes(uid)) continue;
      i.set("blocked", blocked.concat([uid]));
      app.save(i);
    }
  },

  /** Takes [uid] out of [book] (a record), with their end. */
  dropMember(app, book, uid) {
    book.set("listeners", this.list(book, "listeners").filter((x) => x !== uid));
    book.set("checkers", this.list(book, "checkers").filter((x) => x !== uid));
    app.save(book);
    this.setTerm(app, book.id, uid, null);
  },
};

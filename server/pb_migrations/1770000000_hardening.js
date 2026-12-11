/// <reference path="../pb_data/types.d.ts" />
// Hardening:
//  • the logs keep no addresses (nginx's log keeps only the network);
//  • a backup every night, the last 7 kept;
//  • new passwords at least 10 characters (existing ones still sign in);
//  • the users' unused name and avatar fields gone (nothing to upload);
//  • share codes remember who joined by them, and who may not again
//    (pb_hooks: someone removed, or whose time ran out, can't come back
//    with the same code);
//  • changing one's own rows in a book needs one to be in the book still
//    (before, someone removed could still change what they'd written).
const ME = "@request.auth.id";
const GUARD = `${ME} != ""`;
const member = (p) =>
  `${p}owner = ${ME} || ${p}listeners.id ?= ${ME} || ${p}checkers.id ?= ${ME}`;
const writer = (p) => `${p}owner = ${ME} || ${p}listeners.id ?= ${ME}`;

// [collection, author field, who may write]
const DATA = [
  ["sessions", "created_by", writer("book.")],
  ["marks", "author", writer("book.")],
  ["mark_fixes", "fixed_by", writer("book.")],
  ["mark_comments", "author", member("book.")],
  ["mark_links", "author", writer("book.")],
  ["mark_reps", "author", writer("book.")],
];
const unchanged = (f) =>
  `@request.body.book:changed = false && @request.body.${f}:changed = false`;
const before = (f) =>
  `${GUARD} && ((${f} = ${ME} || book.owner = ${ME}) && ${unchanged(f)})`;
const after = (f, can) =>
  `${GUARD} && (((${f} = ${ME} && (${can})) || book.owner = ${ME}) && ${unchanged(f)})`;

migrate((app) => {
  const s = app.settings();
  s.logs.logIP = false;
  s.backups.cron = "0 4 * * *";
  s.backups.cronMaxKeep = 7;
  app.save(s);

  const users = app.findCollectionByNameOrId("users");
  users.fields.getByName("password").min = 10;
  for (const f of ["name", "avatar"]) {
    if (users.fields.getByName(f)) users.fields.removeByName(f);
  }
  app.save(users);

  const invites = app.findCollectionByNameOrId("invites");
  for (const f of ["joined", "blocked"]) {
    if (!invites.fields.getByName(f)) {
      invites.fields.add(new JSONField({ name: f, maxSize: 20000 }));
    }
  }
  app.save(invites);

  for (const [name, f, can] of DATA) {
    const c = app.findCollectionByNameOrId(name);
    c.updateRule = after(f, can);
    app.save(c);
  }
}, (app) => {
  for (const [name, f] of DATA) {
    const c = app.findCollectionByNameOrId(name);
    c.updateRule = before(f);
    app.save(c);
  }
  const invites = app.findCollectionByNameOrId("invites");
  for (const f of ["joined", "blocked"]) invites.fields.removeByName(f);
  app.save(invites);

  const users = app.findCollectionByNameOrId("users");
  users.fields.getByName("password").min = 8;
  app.save(users);

  const s = app.settings();
  s.logs.logIP = true;
  s.backups.cron = "";
  app.save(s);
});

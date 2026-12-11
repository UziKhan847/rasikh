/// <reference path="../pb_data/types.d.ts" />
// Every rule asks for a signed-in user first. Without it, a request with no
// one signed in has an empty @request.auth.id, and "listeners.id ?= ''"
// holds for a book with no listeners (an empty list meets the empty id):
// such a book, and its marks, could be read by anyone.
const GUARD = '@request.auth.id != ""';
const NAMES = ["books", "sessions", "marks", "mark_fixes", "mark_comments",
  "mark_links", "mark_reps", "profile_state"];
const RULES = ["listRule", "viewRule", "createRule", "updateRule", "deleteRule"];

migrate((app) => {
  for (const name of NAMES) {
    let c;
    try {
      c = app.findCollectionByNameOrId(name);
    } catch (_) {
      continue;
    }
    for (const r of RULES) {
      const rule = c[r];
      // null: superusers only; "": anyone (none of these are).
      if (rule === null || rule === undefined || rule === "") continue;
      if (rule.startsWith(GUARD + " && (")) continue;
      c[r] = `${GUARD} && (${rule})`;
    }
    app.save(c);
  }
}, (app) => {
  for (const name of NAMES) {
    let c;
    try {
      c = app.findCollectionByNameOrId(name);
    } catch (_) {
      continue;
    }
    for (const r of RULES) {
      const rule = c[r];
      if (rule && rule.startsWith(GUARD + " && (") && rule.endsWith(")")) {
        c[r] = rule.slice(GUARD.length + 5, -1);
      }
    }
    app.save(c);
  }
});

/// <reference path="../pb_data/types.d.ts" />
// A profile's own things, kept with its account so any device signed in to
// it has them: bookmarks, the last page, progress, settings… One row per
// (owner, key); the value is the app's JSON for that key, merged by the app
// (pb_hooks refuse a write older than the stored copy, as for marks).
// Private: only the account itself reads or writes its rows. They go with
// the account (cascade).
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  const ME = "@request.auth.id";
  app.save(new Collection({
    type: "base",
    name: "profile_state",
    listRule: `owner = ${ME}`,
    viewRule: `owner = ${ME}`,
    createRule: `${ME} != "" && owner = ${ME}`,
    updateRule: `owner = ${ME} && @request.body.owner:changed = false && @request.body.key:changed = false`,
    deleteRule: null,
    fields: [
      { name: "owner", type: "relation", required: true, maxSelect: 1,
        collectionId: users.id, cascadeDelete: true },
      { name: "key", type: "text", required: true, max: 32, pattern: "^[a-z_]+$" },
      { name: "value", type: "json", maxSize: 2000000 },
      { name: "client_updated", type: "number", onlyInt: true },
      { name: "created", type: "autodate", onCreate: true },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
    ],
    indexes: [
      "CREATE UNIQUE INDEX idx_state_owner_key ON profile_state (owner, key)",
      "CREATE INDEX idx_state_owner_updated ON profile_state (owner, updated)",
    ],
  }));
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("profile_state")); } catch (_) {}
});

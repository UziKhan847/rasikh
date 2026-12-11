/// <reference path="../pb_data/types.d.ts" />
// How long a book stays shared with each member. A share code carries the
// length its owner chose (some days from joining, a date, or none); joining
// writes the member's end here. No row, or no end: until the owner removes
// them or they leave. pb_hooks take members whose end has passed out of the
// book (every 10 minutes). Locked to the API: routes in pb_hooks do all the
// reading and writing. Rows go with the book or the member (cascade).
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  const books = app.findCollectionByNameOrId("books");
  app.save(new Collection({
    type: "base",
    name: "share_terms",
    listRule: null, viewRule: null, createRule: null, updateRule: null, deleteRule: null,
    fields: [
      { name: "book", type: "relation", required: true, maxSelect: 1,
        collectionId: books.id, cascadeDelete: true },
      { name: "user", type: "relation", required: true, maxSelect: 1,
        collectionId: users.id, cascadeDelete: true },
      { name: "until", type: "date" },
      { name: "created", type: "autodate", onCreate: true },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
    ],
    indexes: [
      "CREATE UNIQUE INDEX idx_share_terms_book_user ON share_terms (book, user)",
      "CREATE INDEX idx_share_terms_until ON share_terms (until)",
    ],
  }));

  // The length a code gives: days from joining (0: none), or a set end.
  const invites = app.findCollectionByNameOrId("invites");
  invites.fields.add(new NumberField({ name: "share_days", onlyInt: true, min: 0 }));
  invites.fields.add(new DateField({ name: "share_until" }));
  app.save(invites);
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("share_terms")); } catch (_) {}
  const invites = app.findCollectionByNameOrId("invites");
  invites.fields.removeByName("share_days");
  invites.fields.removeByName("share_until");
  app.save(invites);
});

/// <reference path="../pb_data/types.d.ts" />
// Repetitions: how many times one person recited a mark over on one day
// (yyyymmdd). One row per mark, day and person, so counts from two devices
// add up and the mark itself is never rewritten. Every member of the book
// sees them (a teacher, how much a mistake was practised); those who may
// mark it may count. The same rules as mark_links.
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  const books = app.findCollectionByNameOrId("books");
  const ME = "@request.auth.id";
  const member = (p) =>
    `${p}owner = ${ME} || ${p}listeners.id ?= ${ME} || ${p}checkers.id ?= ${ME}`;
  const writer = (p) => `${p}owner = ${ME} || ${p}listeners.id ?= ${ME}`;

  app.save(new Collection({
    type: "base",
    name: "mark_reps",
    listRule: member("book."),
    viewRule: member("book."),
    createRule: `${ME} != "" && author = ${ME} && (${writer("book.")})`,
    updateRule: `(author = ${ME} || book.owner = ${ME}) && @request.body.book:changed = false && @request.body.author:changed = false`,
    deleteRule: null,
    fields: [
      { name: "book", type: "relation", required: true, maxSelect: 1,
        collectionId: books.id, cascadeDelete: true },
      { name: "mark", type: "text", max: 15 },
      { name: "day", type: "number", onlyInt: true, min: 20000101, max: 99991231 },
      { name: "count", type: "number", onlyInt: true, min: 0, max: 1000000 },
      { name: "author", type: "relation", maxSelect: 1, collectionId: users.id },
      { name: "client_updated", type: "number", onlyInt: true },
      { name: "deleted", type: "bool" },
      { name: "created", type: "autodate", onCreate: true },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
    ],
    indexes: ["CREATE INDEX idx_reps_book_updated ON mark_reps (book, updated)"],
  }));
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("mark_reps")); } catch (_) {}
});

/// <reference path="../pb_data/types.d.ts" />
// A book's muṣḥaf: the one its owner reads it in (a script id; empty: none
// yet). Members may switch to it when they open the book.
migrate((app) => {
  const books = app.findCollectionByNameOrId("books");
  books.fields.add(new TextField({ name: "mushaf", max: 40, pattern: "^[a-z_]*$" }));
  app.save(books);
}, (app) => {
  const books = app.findCollectionByNameOrId("books");
  books.fields.removeByName("mushaf");
  app.save(books);
});

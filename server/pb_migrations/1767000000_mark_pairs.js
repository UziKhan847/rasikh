/// <reference path="../pb_data/types.d.ts" />
// A mark over words apart from each other (a swap, a word said for another):
// its other words, "s:a:w,s:a:w" (empty: none).
migrate((app) => {
  const marks = app.findCollectionByNameOrId("marks");
  marks.fields.add(new TextField({ name: "also", max: 120, pattern: "^[0-9:,]*$" }));
  app.save(marks);
}, (app) => {
  const marks = app.findCollectionByNameOrId("marks");
  marks.fields.removeByName("also");
  app.save(marks);
});

/// <reference path="../pb_data/types.d.ts" />
// Signed in stays signed in: a session lasts a year, renewed each time the
// app opens. (A changed password still ends every session at once.)
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  users.authToken.duration = 365 * 24 * 3600;
  app.save(users);
}, (app) => {
  const users = app.findCollectionByNameOrId("users");
  users.authToken.duration = 7 * 24 * 3600;
  app.save(users);
});

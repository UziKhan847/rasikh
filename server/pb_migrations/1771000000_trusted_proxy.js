/// <reference path="../pb_data/types.d.ts" />
// PocketBase sits behind nginx (behind Cloudflare): the visitor's address is
// nginx's X-Real-IP (Cloudflare's CF-Connecting-IP, believed only because
// the firewall lets nothing but Cloudflare reach nginx). With it, the rate
// limits count each visitor, not nginx as one.
migrate((app) => {
  const s = app.settings();
  s.trustedProxy.headers = ["X-Real-IP"];
  s.trustedProxy.useLeftmostIP = false;
  app.save(s);
}, (app) => {
  const s = app.settings();
  s.trustedProxy.headers = [];
  app.save(s);
});

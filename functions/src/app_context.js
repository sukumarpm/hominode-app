"use strict";

// Physical Firebase applications are attested by Firebase App Check. The
// selected workspace is not an identity or an authorization grant.
const APP_CONTEXTS = Object.freeze({
  "1:551984029668:android:ef652ea4d8e070ca0db1f1": {
    appId: "resident",
    platform: "android",
    role: "resident",
  },
  "1:551984029668:ios:cb57ef578d5066b50db1f1": {
    appId: "resident",
    platform: "ios",
    role: "resident",
  },
  "1:551984029668:web:1a46284d081d68170db1f1": {
    appId: "resident",
    platform: "web",
    role: "resident",
  },
  "1:551984029668:android:322fd085a03f0ff70db1f1": {
    appId: "admin",
    platform: "android",
    role: "admin",
  },
  "1:551984029668:ios:c385b8730137f2710db1f1": {
    appId: "admin",
    platform: "ios",
    role: "admin",
  },
  "1:551984029668:web:5845083359a375d90db1f1": {
    appId: "admin",
    platform: "web",
    role: "admin",
  },
  "1:551984029668:android:93f99854319c9f9a0db1f1": {
    appId: "security",
    platform: "android",
    role: "security",
  },
  "1:551984029668:ios:7063832b4b5d53fc0db1f1": {
    appId: "security",
    platform: "ios",
    role: "security",
  },
});

// Existing applications keep their original role when workspaceRole is absent.
// Only the Resident mobile binary is reused as the Hominode single app.
// Every caller must still enforce its existing canonical role/profile checks.
function resolveAppContext(app, workspaceRole) {
  const firebaseAppId = typeof app?.appId === "string" ? app.appId.trim() : "";
  if (!Object.hasOwn(APP_CONTEXTS, firebaseAppId)) return null;
  const context = APP_CONTEXTS[firebaseAppId];
  const role = workspaceRole === undefined ? context.role : workspaceRole;
  if (!["resident", "admin", "security"].includes(role)) return null;
  const singleMobileHost = context.role === "resident" &&
    ["android", "ios"].includes(context.platform);
  if (role !== context.role && !singleMobileHost) return null;
  return {...context, appId: role, role, firebaseAppId};
}

module.exports = {APP_CONTEXTS, resolveAppContext};

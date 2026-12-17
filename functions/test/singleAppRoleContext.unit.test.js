const test = require("node:test");
const assert = require("node:assert/strict");
const {APP_CONTEXTS, resolveAppContext} = require("../src/app_context");
const appFor = (role, platform) => ({
  appId: Object.keys(APP_CONTEXTS).find(id =>
    APP_CONTEXTS[id].role === role && APP_CONTEXTS[id].platform === platform),
});

test("Single App: all legacy app IDs keep the original context without a selected role", () => {
  for (const [firebaseAppId, context] of Object.entries(APP_CONTEXTS)) {
    assert.deepEqual(resolveAppContext({appId:firebaseAppId}), {...context, firebaseAppId});
    assert.deepEqual(resolveAppContext({appId:firebaseAppId}, context.role), {...context, firebaseAppId});
  }
});

test("Single App: only the Resident iOS and Android app IDs can select other roles", () => {
  for (const platform of ["android", "ios"]) {
    const app = appFor("resident", platform);
    for (const role of ["resident", "admin", "security"]) {
      assert.deepEqual(resolveAppContext(app, role), {
        appId:role, role, platform, firebaseAppId:app.appId,
      });
    }
  }
  for (const [id, context] of Object.entries(APP_CONTEXTS)) {
    if (context.role === "resident" && context.platform !== "web") continue;
    for (const role of ["resident", "admin", "security"]) {
      if (role !== context.role) assert.equal(resolveAppContext({appId:id}, role), null);
    }
  }
});

test("Single App: untrusted app IDs and invalid role selections fail closed", () => {
  for (const app of [null, {}, {appId:"constructor"}, {appId:"__proto__"}, {appId:"forged"}, {appId:123}]) {
    assert.equal(resolveAppContext(app, "admin"), null);
  }
  const app = appFor("resident", "ios");
  for (const role of [null, "", "superAdmin", "Admin", {}, [], " admin "]) {
    assert.equal(resolveAppContext(app, role), null);
  }
});

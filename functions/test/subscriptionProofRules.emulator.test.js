"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const {initializeTestEnvironment, assertSucceeds, assertFails} = require("@firebase/rules-unit-testing");
const {doc, setDoc} = require("firebase/firestore");
const {ref, uploadBytes, getMetadata, listAll, deleteObject} = require("firebase/storage");
const {jpeg} = require("./helpers/storage_images_fixture");

const firestoreHost = process.env.FIRESTORE_EMULATOR_HOST;
const storageHost = process.env.FIREBASE_STORAGE_EMULATOR_HOST || process.env.STORAGE_EMULATOR_HOST;
const projectId = "demo-hominode-subscription-proof";
const bucket = projectId + ".appspot.com";
const phone = "+15550000001";
const claims = {phone_number:phone, firebase:{sign_in_provider:"phone"}};
const bytes = new Uint8Array(jpeg);
const metadata = {contentType:"image/jpeg"};

test("subscription proof upload and review retain verified Admin/tenant/owner boundaries",
  {skip:!firestoreHost || !storageHost}, async () => {
    for (const address of [firestoreHost, storageHost]) {
      assert.match(address, /^(?:http:\/\/)?(?:127\.0\.0\.1|localhost):\d+$/);
    }
    const address = (value) => {
      const [host, port] = value.replace(/^http:\/\//, "").split(":");
      return {host, port:Number(port)};
    };
    const root = path.resolve(__dirname, "../..");
    const env = await initializeTestEnvironment({
      projectId,
      firestore:{...address(firestoreHost), rules:fs.readFileSync(path.join(root,"firestore.rules"),"utf8")},
      storage:{...address(storageHost), rules:fs.readFileSync(path.join(root,"storage.rules"),"utf8")},
    });
    try {
      await env.withSecurityRulesDisabled(async context => {
        const db = context.firestore();
        await Promise.all([
          ["owner","admin",["GREEN-WAVE"],true],
          ["peer","admin",["GREEN-WAVE"],true],
          ["foreign","admin",["BLUE-VALLEY"],true],
          ["inactive","admin",["GREEN-WAVE"],false],
          ["super","superAdmin",[],true],
        ].map(([uid,role,authorizedCommunityIds,isActive]) =>
          setDoc(doc(db,"admins",uid),{uid,phoneNumber:phone,role,authorizedCommunityIds,isActive})));
      });
      const storage = (uid, token = claims) => uid
        ? env.authenticatedContext(uid,token).storage(bucket)
        : env.unauthenticatedContext().storage(bucket);
      const prefix = "subscription-payment-proofs/GREEN-WAVE/";
      const name = prefix + "owner/" + Date.now() + ".jpg";
      const object = (uid, objectPath = name, token = claims) => ref(storage(uid, token),objectPath);
      await assertSucceeds(uploadBytes(object("owner"), bytes, metadata));
      await assertSucceeds(getMetadata(object("owner")));
      await assertSucceeds(getMetadata(object("super")));
      await assertFails(getMetadata(object("peer")));
      await assertFails(getMetadata(object("foreign")));
      await assertFails(uploadBytes(object("owner"), bytes, metadata)); // no overwrite
      await assertFails(deleteObject(object("owner")));
      await assertFails(listAll(ref(storage("owner"),prefix+"owner")));
      await assertFails(uploadBytes(object("foreign",prefix+"foreign/new.jpg"),bytes,metadata));
      await assertFails(uploadBytes(object("inactive",prefix+"inactive/new.jpg"),bytes,metadata));
      await assertFails(uploadBytes(object("peer",prefix+"owner/new.jpg"),bytes,metadata));
      await assertFails(uploadBytes(object("owner",prefix+"owner/wrong-phone.jpg",{...claims,phone_number:"+15550000002"}),bytes,metadata));
      await assertFails(uploadBytes(object(null,prefix+"owner/anonymous.jpg"),bytes,metadata));
      await assertFails(uploadBytes(object("owner",prefix+"owner/not-image.txt"),bytes,{contentType:"text/plain"}));
    } finally {
      await env.cleanup();
    }
  });

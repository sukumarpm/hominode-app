"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {getCommercialSubscriptionDetailsCore: getDetails} = require("../src/subscription_commercial_details");

const auth = {uid:"admin",token:{phone_number:"+919876543210",firebase:{sign_in_provider:"phone"}}};
function fixture({role="superAdmin",active=true}={}) {
  const now = Date.now();
  const records = new Map([
    ["admins/admin",{uid:"admin",phoneNumber:auth.token.phone_number,role,isActive:active}],
    ["subscriptions/GREEN-WAVE",{
      schemaVersion:2,communityId:"GREEN-WAVE",planId:"premium",status:"active",
      startsAtMs:now-1000,endsAtMs:now+365*86400000,
      price:{totalMinor:120000,discountBps:1000,paymentSchedule:"yearly"},
      obligations:[{installment:1,amountMinor:120000,verifiedPaidMinor:25000,
        originalDueAtMs:now+86400000,extendedDueAtMs:null,sentReminderStages:[]}],
    }],
  ]);
  const collection = name => ({
    doc(id) {
      const path = name + "/" + id;
      return {
        async get() {
          const value = records.get(path);
          return {exists:value !== undefined,data:()=>value};
        },
        collection(child) { return collection(path + "/" + child); },
      };
    },
  });
  return {db:{collection},records};
}

test("returns payment balances and renewal state only to an active verified Super Admin",async()=>{
  const f=fixture();
  const result=await getDetails({db:f.db,auth,data:{communityId:"GREEN-WAVE"}});
  assert.equal(result.planId,"premium");
  assert.equal(result.price.totalMinor,120000);
  assert.equal(result.obligations[0].amountMinor,120000);
  assert.equal(result.obligations[0].verifiedPaidMinor,25000);
  assert.equal(result.obligations[0].outstandingMinor,95000);
  assert.equal(result.renewal,null);
});
test("rejects non-Super Admin and inactive profiles",async()=>{
  await assert.rejects(getDetails({db:fixture({role:"admin"}).db,auth,data:{communityId:"GREEN-WAVE"}}),{code:"permission-denied"});
  await assert.rejects(getDetails({db:fixture({active:false}).db,auth,data:{communityId:"GREEN-WAVE"}}),{code:"permission-denied"});
});

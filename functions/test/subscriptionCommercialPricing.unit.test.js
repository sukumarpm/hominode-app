"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {DEFAULT_PRICING, validatePricing, getCommercialPricingCore, updateCommercialPricingCore} =
  require("../src/subscription_commercial_pricing");
const auth = {uid:"admin", token:{phone_number:"+919876543210", firebase:{sign_in_provider:"phone"}}};
function fixture({role="superAdmin", active=true, phone=auth.token.phone_number, initial=null}={}) {
  let pricing=initial;
  const history=[];
  const db={collection(name){return {doc(id){return {path:name+"/"+id,
    collection(child){return {doc(){return {path:name+"/"+id+"/"+child+"/event"};}};}};}};},
    async runTransaction(fn){
      return fn({
        async get(ref){
          const data=ref.path==="admins/admin"?{uid:"admin",phoneNumber:phone,role,isActive:active}:pricing;
          return {exists:data!==null,data:()=>data};
        },
        set(ref,data){assert.equal(ref.path,"subscriptionConfiguration/commercialPricing");pricing={...pricing,...data};},
        create(ref,data){assert.match(ref.path,/commercialPricing\/history\//);history.push(data);},
      });
    }};
  return {db,history,pricing:()=>pricing};
}
test("defaults are returned without writing; explicit save initializes pricing and audit",async()=>{
  const f=fixture();
  assert.deepEqual(await getCommercialPricingCore({db:f.db,auth}),{...DEFAULT_PRICING,configured:false});
  assert.equal(f.pricing(),null);
  assert.deepEqual(await updateCommercialPricingCore({db:f.db,auth,data:DEFAULT_PRICING}),{...DEFAULT_PRICING,configured:true});
  assert.equal(f.history.length,1);
  assert.equal(f.history[0].previous,null);
  assert.equal(f.history[0].actorUid,"admin");
  const changed={annualPricesMinor:{essential:600000,premium:900000},halfYearlySurchargeBps:500};
  await updateCommercialPricingCore({db:f.db,auth,data:changed});
  assert.deepEqual(f.history[1].previous,DEFAULT_PRICING);
  assert.deepEqual(await getCommercialPricingCore({db:f.db,auth}),{...changed,configured:true});
  await updateCommercialPricingCore({db:f.db,auth,data:changed});
  assert.equal(f.history.length,2);
});
test("both operations require active matching Super Admin phone identity",async()=>{
  for(const config of [{role:"admin"},{active:false},{phone:"+919999999999"}]){
    const f=fixture(config);
    await assert.rejects(getCommercialPricingCore({db:f.db,auth}),{code:"permission-denied"});
    await assert.rejects(updateCommercialPricingCore({db:f.db,auth,data:DEFAULT_PRICING}),{code:"permission-denied"});
    assert.equal(f.pricing(),null);
  }
  await assert.rejects(getCommercialPricingCore({db:fixture().db,auth:null}),{code:"unauthenticated"});
});
test("invalid price, surcharge, and extra fields are rejected",()=>{
  for(const data of [
    {...DEFAULT_PRICING,annualPricesMinor:{essential:0,premium:1078800}},
    {...DEFAULT_PRICING,annualPricesMinor:{essential:718800.5,premium:1078800}},
    {...DEFAULT_PRICING,annualPricesMinor:{essential:718800,premium:1078800,promotional:0}},
    {...DEFAULT_PRICING,halfYearlySurchargeBps:10001},
    {...DEFAULT_PRICING,halfYearlySurchargeBps:-1},
    {...DEFAULT_PRICING,halfYearlySurchargeBps:"1000"},
    {...DEFAULT_PRICING,activate:true},
  ]) assert.throws(()=>validatePricing(data),{code:"invalid-argument"});
});

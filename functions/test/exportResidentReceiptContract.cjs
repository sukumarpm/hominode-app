// Produces actual backend output from the existing isolated unit store for Flutter contract tests.
const {fixture}=require('./helpers/payment_v2_cases');
const {sosStore}=require('./helpers/sos_store');
const {residentAuth}=require('./helpers/billing_v2_receipt_cases');
const {getResidentBillingV2ReceiptCore}=require('../src/billing_v2_receipt');
(async()=>{
 const f=await fixture(async()=>({db:sosStore()}));const settled=await f.pay();
 const response=await getResidentBillingV2ReceiptCore({db:f.db,auth:residentAuth,data:{transactionId:settled.transactionId}});
 process.stdout.write(JSON.stringify(response));
})().catch(()=>{process.exitCode=1;});

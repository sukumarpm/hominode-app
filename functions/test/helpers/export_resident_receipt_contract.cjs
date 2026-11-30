// Test-only bridge: exercise the real B backend with an isolated in-memory store
// so Flutter validates its actual response, rather than only a copied fixture.
const {sosStore} = require('./sos_store');
const {fixture} = require('./payment_v2_cases');
const {residentAuth} = require('./billing_v2_receipt_cases');
const {getResidentBillingV2ReceiptCore: getReceipt} = require('../../src/billing_v2_receipt');

async function main() {
  const responses = {};
  for (const method of ['upi', 'cash', 'bank_transfer', 'cheque']) {
    const objects = new Map();
    const f = await fixture(async () => ({
      db: sosStore(),
      bucket: {file: path => ({getMetadata: async () => [objects.get(path)]})},
      upload: async (path, metadata) => objects.set(path, {
        name: path, generation: '123', size: '10', contentType: 'image/jpeg', metadata,
      }),
    }), [1000, 800]);
    const result = method === 'upi'
      ? await f.proof(2000, 0, 'receipt-contract', 2, 'BANK-REFERENCE')
        .then(proof => proof.approve({confirmedAmountMinor: 2000}))
      : await f.pay({amountMinor: 2000, paymentMethod: method});
    responses[method] = await getReceipt({db: f.db, auth: residentAuth,
      data: {transactionId: result.transactionId}});
  }
  process.stdout.write(JSON.stringify(responses));
}

main().catch(error => {console.error(error); process.exitCode = 1;});

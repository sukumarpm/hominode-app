# Visitor notification diagnosis and minimal fix

Checked on 2026-11-16. Existing branches and local changes were preserved. No deploy, commit, push or production data mutation was performed.

## Findings and evidence

1. **Admin approval requests had no notification producer.** The existing `dispatchVisitorDecisionNotification` subscribes only to visitor updates, and `eventForTransition` had no request-created event. An invitation is created with `status: expected`, `authorizationManaged: true`, `authorizationState: pending_admin`, and an enforced policy snapshot when approval is required. That creation could never reach the update-only trigger. Aggregate counts confirmed zero `visitor_approval_requested` notifications and zero corresponding delivery records.
2. **Existing visitor pushes were incompatible with mobile.** The deployed dispatcher included `visitorId`, `visitorName`, `status`, `actorUid` and `eventAt` in FCM data. The shared mobile parser rejects unknown fields; it accepts only `type`, `entityId`, `communityId`, optional `eventType` and optional `route`. This affects foreground presentation/tap handling, independently of in-app document creation. A background OS-rendered FCM alert alone is not proof that application routing accepted the payload.
3. **Resident inbox creation is not globally broken or undeployed.** Deployment metadata showed the existing update trigger active on `visitors/{visitorId}`. Its deployed source matched the local dispatcher before this change, and the deployed decision callable matched the local approval/rejection implementation. Both write the fields required by the transition detector. Read-only notification/delivery aggregations found 11 `visitor_approved` and one `visitor_rejected` notification, with matching delivery counts. All 12 matched the canonical Resident `audience`, `role` and `appId` fields. Request-log metadata showed 16 successful HTTP 200 invocations within the inspected three-day window. These aggregate observations do not identify an individual missing item or prove its recipient's profile/session was eligible.
4. **The current inbox contracts match the producer.** Both Web apps require `communityId`, `recipientId`, `audience`, `role`, and `appId`; Admin mobile uses the same fields plus newest-first ordering, and Resident mobile merges canonical visitor notifications into its existing inbox. Neither Web inbox filters by push delivery success. The required existing notification indexes were confirmed READY. Emulator and Web/mobile tests prove these current consumers show canonical request/approval/rejection records, including failed/no-device pushes. No client query/schema change was justified.
5. **A transaction-retry bug could resend pushes.** The delivery claim used a variable set inside the transaction callback. After an aborted attempt, a retry that encountered another transaction's existing claim could leave the variable true. The committed transaction return value now determines ownership of the push attempt.

Diagnosis did not read production `visitors` documents, notification contents, recipient identities or credentials. Read-only operational checks were limited to deployment/source artifacts, request-status metadata, index metadata and count aggregations on `notifications` / `visitorNotificationDeliveries`. The aggregate evidence establishes that Resident items are being created; the precise cause of the reported individual Resident Web visibility problem was not established without inspecting account-specific records/session state. It is not presented as a proven Web rendering fix.

## Implementation

- Add `dispatchVisitorApprovalRequestNotification`, a companion `onDocumentCreated` trigger, without replacing or changing the event type of the existing update trigger. Both call **the same** `dispatchVisitorDecisionCore`.
- Recognize a request only on creation, from a confirmed managed pending invitation whose enforced creation-policy snapshot requires approval (all residents, verified tenant classification, or active emergency). Auto-authorized/disabled-policy records, unmanaged legacy flags and ordinary updates do not produce request notifications.
- Query `admins` by `authorizedCommunityIds array-contains communityId`, then enforce canonical UID/document-ID equality, `role: admin`, active membership, and the existing recipient/community eligibility checks. Do not use the invitation's legacy `adminId`, phone aliases, device owners or Super Admins as recipients.
- Reuse `notifications`, `visitorNotificationDeliveries`, `visitorNotificationId`, `notificationAudienceKey`, registered `notificationDevices`, token batching, bounded push retries and stale-token cleanup. There is no new queue, collection, token registry or messaging architecture.
- Create the private inbox and delivery claim atomically **before** push lookup/sending. Per-recipient IDs remain deterministic (`visitorId`, event type, recipient UID); existing Resident event IDs remain compatible with `sendNotification`'s server-managed visitor behavior. Duplicate/retried events never resend a claimed push, including when its previous outcome was failed/no-devices.
- Use canonical Admin/Resident `recipientId`, `communityId`, `audience`, `role` and `appId`, `type: visitor`, `isRead: false`, server timestamps and an existing supported `medium` priority. Resident approval and rejection transitions retain their existing event names and handling.
- Reduce FCM data to `type`, notification `entityId`, `communityId`, `eventType`. Clients authorize and fetch the private inbox item through existing routing. Never include QR tokens, manual codes, credential hashes, phone numbers, purpose or vehicle details. Existing credential-shaped redaction also applies to visitor-name copy.
- New creation-trigger retries are enabled for failures before inbox persistence or partial Admin fanout. Canonical ineligibility is skipped; infrastructure errors remain errors instead of being silently mistaken for ineligibility. The existing update-trigger retry policy remains unchanged. FCM failures retain inbox records and never update/reverse visitor invitation, policy, approval or credential state.

No changes were needed in `notifications.js`, `visitor_credentials.js`, `visitor_policy_management.js`, Firestore rules/indexes, Web runtime code, mobile runtime code or push registration.

## Validation

| Check | Result |
| --- | --- |
| Focused backend tests | 59 passed |
| Firestore emulator suite | 27 passed |
| Admin Web notifications/data/visitor-policy tests | 82 passed |
| Resident Web notifications/routing/data/visitor-service tests | 25 passed |
| Resident mobile/shared payload compatibility tests | 18 passed |
| Both Web TypeScript/production builds | Passed |
| JavaScript syntax and whitespace checks | Passed |

Backend cases invoke actual invitation and decision cores, not fabricated transition shapes alone. They cover multiple eligible Admins, no-device inbox persistence, exclusion of inactive/foreign/alias/Super Admin recipients, no approval-required event under auto/disabled policy, current approval/rejection fields, credentials after approval, concurrent duplicate triggers, aborted transaction claims, push outages, moved/inactive hosts and credential redaction.

Emulator cases additionally exercise the exact Admin Web, Admin mobile, Resident Web/mobile and unread queries, recipient-only reads and read-state updates, denial of cross-community/cross-recipient access, denial of Super Admin operational access, and backend-only notification/delivery writes. Existing Resident client/credential, gate-entry and security-notification compatibility suites also pass.

Mobile tests were run through the Resident app's existing dependency graph. Running the shared package standalone exposes an existing missing `firebase_app_check` dependency in that package's own test configuration; using the app harness, which already provides it, passes all 18 tests. Dependency manifests were left unchanged.

Reproduction commands:

```sh
# lyvo1/functions
node --test test/visitorNotificationWorkflow.unit.test.js test/visitor_notifications.test.js test/notifications.unit.test.js test/visitor_credentials.test.js test/visitor_policy_management.test.js
./node_modules/.bin/firebase emulators:exec --project demo-hominode-visitor-notifications --only firestore 'node --test --test-concurrency=1 test/visitorNotifications.emulator.test.js test/visitorResidentClients.firestore.emulator.test.js test/visitorPhase1.firestore.emulator.test.js test/securityNotificationRead.rules.emulator.test.js'

# hominode-admin-web
npx vitest run src/test/notifications.test.tsx src/test/data.test.tsx src/test/visitorPolicy.test.tsx
npm run build

# hominode-resident-web
npx vitest run src/test/visitorNotifications.test.tsx src/test/ResidentNotificationRouting.test.tsx src/test/data.test.tsx src/test/residentVisitorService.test.ts
npm run build

# lyvo1/resident_app
flutter test --no-pub test/visitor_notification_compatibility_test.dart test/moderation_notification_compatibility_test.dart test/resident_notification_router_test.dart ../packages/hominode_notifications/test/notification_payload_test.dart
```

## Required deployment order (not executed)

1. Deploy only the updated existing `dispatchVisitorDecisionNotification` handler, preserving its update trigger. This fixes visitor push-envelope compatibility and transactional claim ownership for decisions/gate events.
2. Deploy the new `dispatchVisitorApprovalRequestNotification` creation trigger. It uses the same updated dispatcher and existing delivery infrastructure. This is additive; there is no delete/recreate operation on the existing trigger.
3. Verify with synthetic records in a non-production test environment: pending invitation reaches two scoped Admin inboxes, approve/reject reaches the host inbox, push failure leaves in-app records, and no credentials appear in copy/payloads.

No rules or index deployment is required. No visitor-policy, credential or generic notification callable deployment is required. No Web deployment is necessary because only tests changed there. No new mobile build is needed for the checked-in clients: their existing inbox consumers, device registration, shared payload parser and authorized notification routers support these documents and the reduced push envelope. This is a compatibility statement about the inspected source, not an audit of installed app versions.

Existing historical missing notifications are not backfilled, and failed historical pushes are not replayed. The fix applies to new confirmed transitions after the relevant handler deployment.

## Files changed

`lyvo1`:

- `functions/src/visitor_notifications.js`
- `functions/src/index.js`
- `functions/test/helpers/visitor_notification_cases.js`
- `functions/test/visitorNotificationWorkflow.unit.test.js`
- `functions/test/visitorNotifications.emulator.test.js`
- `packages/hominode_notifications/test/notification_payload_test.dart`
- `resident_app/test/visitor_notification_compatibility_test.dart`
- `docs/VISITOR_NOTIFICATION_FIX.md`

`hominode-admin-web`: `src/test/notifications.test.tsx`.

`hominode-resident-web`: `src/test/visitorNotifications.test.tsx`.

The pre-existing changes to `functions/test/visitorPolicy.firestore.emulator.test.js` and `.chat-ui-backup/` were left untouched.

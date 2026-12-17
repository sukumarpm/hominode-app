# Performance Optimization Phase 2A notes

## Resident Wall startup

Wall entry intentionally performs two server callable requests in sequence:

1. `getCurrentCommunityEntitlement` gates navigation using the current server-authored subscription and feature state.
2. `readVisibleWall` loads the feed using current resident identity, community/building visibility, block list and moderation state.

`readVisibleWall` does not check subscription entitlement, so removing the first request would bypass the current feature gate. The first request also must complete before the app decides whether to open the Wall. Keep both calls. The Flutter wall screen then makes one feed request and opens one bounded moderation-change subscription; the subscription is not another callable.

Focused Flutter tests verify that denied entitlements do not pass the access policy and that a Wall screen startup calls its feed service once and starts its moderation subscription once.

## Synthetic web measurements

The focused Admin action tests inject fixed per-operation delays. These are controlled synthetic timings, not Firebase production measurements. Authority validation still performs two server reads; under 25 ms simulated latency per read, concurrent completion was 26.5 ms versus a 50 ms sequential counterfactual. Event image uploads are limited to three concurrent workers. With 20 ms simulated upload latency and immediate URL lookup, the sequential baseline versus concurrent transfer time was 22.3 vs 22.7 ms for 1 image, 66.4 vs 22.2 ms for 3 images, and 132.5 vs 45.2 ms for 6 images. End-to-end concurrent workflow times were 23.3, 22.3 and 45.7 ms. Tests assert peak upload concurrency never exceeds three, all in-flight operations settle before cleanup, and selection order is retained when completions arrive out of order.

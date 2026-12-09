# Why this copy of flutter_webrtc exists

Vendored 2026-11-25 from pub.dev flutter_webrtc 1.6.3; moved to 1.7.0 on
2026-12-09 (branch livekit-fair), the version livekit_client 2.15.0 pins, so
both arms of the LiveKit comparison run the same engine and the same patch
(lab/livekit/PARITY.md). The patch applied to 1.7.0 unchanged. Originally (without `example/`
and without the libwebrtc prebuilt, which CMake fetches from
`third_party/libwebrtc_version.ini`). One change: the desktop `initialize()`
option `fieldTrials`, a list of whole libwebrtc field trial entries
("Key/Value/") passed to `LibWebRTC::InitializeWithFieldTrials` beside the
plugin's own two. Files: `common/cpp/src/flutter_webrtc.cc`,
`common/cpp/src/flutter_webrtc_base.cc`,
`common/cpp/include/flutter_webrtc_base.h`, `lib/src/native/utils.dart`
(doc only). Added 2026-12-03: the same option on Android, appended to the
plugin's own field trial string before `PeerConnectionFactory.initialize`
(`android/src/main/java/com/cloudwebrtc/webrtc/MethodCallHandlerImpl.java`).
iOS and macOS still ignore it.

Used by every call since 2026-12-03 (`defaultFieldTrials` in
`packages/tremulator_calls/lib/src/field_trials.dart`), and by the lab (E5g, `docs/GATE2-CALLS-PLAN.md`) to turn off the
loss-based estimator's padding (`lab/e5/PADDING.md`). Proof it reaches
libwebrtc: `packages/tremulator_calls/example/integration_test/field_trials_test.dart`,
failed on the stock plugin (`lab/tool/results/field_trials_without.log`).
Diff against the pub.dev copy to see the whole change.

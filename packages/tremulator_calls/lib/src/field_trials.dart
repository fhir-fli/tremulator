import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// libwebrtc field trials every call is made with, each a whole
/// "Key/Value/" entry. They are process global and read once, when the
/// plugin makes its peer connection factory, so they go to
/// `WebRTC.initialize` before anything else touches the plugin
/// ([initializeWebRtc]).
///
/// No bandwidth probe at the moment video starts
/// (lab/e5/RESULTS-video-start.md). libwebrtc's two first probes wait for a
/// packet of 200 bytes or more, which sound never sends, so they fired with
/// the first video packet, together with the probe for the added video
/// (bitrate_prober.cc, branch-heads/7871). On the 300 kbit/s P2 link that
/// burst tripped the delay back-off and paused the video in 22 of 24 calls.
/// With both trials, against E5 matched (three 3-minute relayed calls each),
/// P2 frozen video on the shaped phone fell from 7.28 to 5.06 s/min (median);
/// P3 was 5.75 vs 5.94, a difference that comes from the guard's start
/// landing at 11 or 12 s (lab/e5/p3_noprobe_check.txt); P1 still met Gate
/// 5's policy.
///
/// - `WebRTC-Bwe-ProbingBehavior/min_packet_size:0/`: the first probes run
///   at connect, on the sound, while the guard still holds video back.
/// - `WebRTC-Bwe-ProbingConfiguration/probe_max_allocation:false/`: no
///   probe when video is added.
const List<String> defaultFieldTrials = [
  'WebRTC-Bwe-ProbingBehavior/min_packet_size:0/',
  'WebRTC-Bwe-ProbingConfiguration/probe_max_allocation:false/',
];

/// Gives [fieldTrials] (with any other plugin [options]) to
/// `WebRTC.initialize`. Call it before anything else touches the plugin,
/// a renderer included; later it changes nothing.
///
/// The vendored plugin applies `fieldTrials` on Linux, Windows and Android
/// (third_party/flutter_webrtc/TREMULATOR-PATCH.md); iOS and macOS ignore
/// it. In a browser there is nothing to give: the browser's own libwebrtc
/// is used, and the plugin's initialize throws there, so this returns.
Future<void> initializeWebRtc({
  List<String> fieldTrials = defaultFieldTrials,
  Map<String, Object> options = const {},
}) async {
  if (kIsWeb) {
    return;
  }
  await WebRTC.initialize(
    options: {
      ...options,
      if (fieldTrials.isNotEmpty) 'fieldTrials': fieldTrials,
    },
  );
}

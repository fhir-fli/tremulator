import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:tremulator_calls/tremulator_calls.dart';

final _t0 = DateTime.utc(2026, 12, 10);

/// One reading of a call's statistics, in the shape and names the plugin
/// returns (W3C webrtc-stats), with the counters given.
List<StatsReport> _reading({
  required int bytesSent,
  required int bytesReceived,
  required int audioLost,
  required int audioReceived,
  int? videoLost,
  int? videoReceived,
  int? framesDecoded,
  int? framesEncoded,
  double rtt = 0.2,
  double available = 300000,
  double jitter = 0.012,
  double fractionLost = 0.02,
}) => [
  StatsReport('T01', 'transport', 0, {
    'bytesSent': bytesSent,
    'bytesReceived': bytesReceived,
    'selectedCandidatePairId': 'CP1',
  }),
  StatsReport('CP1', 'candidate-pair', 0, {
    'currentRoundTripTime': rtt,
    'availableOutgoingBitrate': available,
  }),
  StatsReport('IA', 'inbound-rtp', 0, {
    'kind': 'audio',
    'packetsLost': audioLost,
    'packetsReceived': audioReceived,
    'jitter': jitter,
  }),
  StatsReport('RIA', 'remote-inbound-rtp', 0, {
    'kind': 'audio',
    'fractionLost': fractionLost,
  }),
  if (videoReceived != null)
    StatsReport('IV', 'inbound-rtp', 0, {
      'kind': 'video',
      'packetsLost': videoLost,
      'packetsReceived': videoReceived,
      'framesDecoded': framesDecoded,
    }),
  if (framesEncoded != null)
    StatsReport('OV', 'outbound-rtp', 0, {
      'kind': 'video',
      'framesEncoded': framesEncoded,
    }),
];

void main() {
  test('the first reading only sets the counters', () {
    final m = QualityMeter();
    expect(
      m.sample(
        _reading(
          bytesSent: 0,
          bytesReceived: 0,
          audioLost: 0,
          audioReceived: 0,
        ),
        _t0,
        relayed: false,
      ),
      isNull,
    );
  });

  test('an interval gives rates, loss and the latest round trip', () {
    final m = QualityMeter()
      ..sample(
        _reading(
          bytesSent: 1000,
          bytesReceived: 2000,
          audioLost: 10,
          audioReceived: 500,
          videoLost: 0,
          videoReceived: 100,
          framesDecoded: 50,
          framesEncoded: 60,
        ),
        _t0,
        relayed: true,
      );
    // 5 s later: 25,000 bytes sent (40 kbit/s), 50,000 received (80),
    // 5 of 250 sound packets lost (2%), 3 of 300 video (1%), 75 frames
    // decoded (15/s), 100 encoded (20/s).
    final q = m.sample(
      _reading(
        bytesSent: 26000,
        bytesReceived: 52000,
        audioLost: 15,
        audioReceived: 745,
        videoLost: 3,
        videoReceived: 397,
        framesDecoded: 125,
        framesEncoded: 160,
        rtt: 0.215,
      ),
      _t0.add(const Duration(seconds: 5)),
      relayed: true,
    )!;
    expect(q.toJson(), {
      'seconds': 5.0,
      'relayed': true,
      'round_trip_ms': 215.0,
      'available_out_kbps': 300.0,
      'sent_kbps': 40.0,
      'received_kbps': 80.0,
      'audio_loss_in_pct': 2.0,
      'audio_loss_out_pct': 2.0,
      'audio_jitter_ms': 12.0,
      'video_loss_in_pct': 1.0,
      'video_sent_fps': 20.0,
      'video_decoded_fps': 15.0,
    });
  });

  test('a call with no video leaves the video fields empty', () {
    final m = QualityMeter()
      ..sample(
        _reading(
          bytesSent: 0,
          bytesReceived: 0,
          audioLost: 0,
          audioReceived: 0,
        ),
        _t0,
        relayed: false,
      );
    final q = m.sample(
      _reading(
        bytesSent: 100,
        bytesReceived: 100,
        audioLost: 0,
        audioReceived: 250,
      ),
      _t0.add(const Duration(seconds: 5)),
      relayed: false,
    )!;
    expect(q.videoLossInPct, isNull);
    expect(q.videoSentFps, isNull);
    expect(q.videoDecodedFps, isNull);
    expect(q.audioLossInPct, 0);
  });

  test('a counter that went backwards (a new stream after a restart) gives '
      'no rate for that interval rather than a negative one', () {
    final m = QualityMeter()
      ..sample(
        _reading(
          bytesSent: 5000,
          bytesReceived: 5000,
          audioLost: 4,
          audioReceived: 400,
        ),
        _t0,
        relayed: false,
      );
    final q = m.sample(
      _reading(
        bytesSent: 100,
        bytesReceived: 100,
        audioLost: 0,
        audioReceived: 10,
      ),
      _t0.add(const Duration(seconds: 5)),
      relayed: false,
    )!;
    expect(q.sentKbps, isNull);
    expect(q.audioLossInPct, isNull);
  });
}

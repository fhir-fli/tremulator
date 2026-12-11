import 'package:flutter_webrtc/flutter_webrtc.dart';

/// How a connected call's link behaved over one interval: what the phone
/// can say about the network from its own statistics, and nothing about who
/// is calling or what is said.
///
/// Every field is read from the W3C "Identifiers for WebRTC's Statistics
/// API" (webrtc-stats) dictionaries the plugin returns, under the names
/// that recommendation gives them. Rates and counts cover the interval since
/// the sample before; a field is null when the statistics did not carry it
/// (no video, or the first sample of a counter).
class QualitySample {
  /// One interval's measures.
  const QualitySample({
    required this.seconds,
    required this.relayed,
    this.roundTripMs,
    this.availableOutgoingKbps,
    this.sentKbps,
    this.receivedKbps,
    this.audioLossInPct,
    this.audioLossOutPct,
    this.audioJitterMs,
    this.videoLossInPct,
    this.videoSentFps,
    this.videoDecodedFps,
  });

  /// Seconds the interval covers.
  final double seconds;

  /// Whether the call goes through the relay (TURN) server.
  final bool relayed;

  /// RTCIceCandidatePairStats.currentRoundTripTime of the selected pair, in
  /// ms.
  final double? roundTripMs;

  /// RTCIceCandidatePairStats.availableOutgoingBitrate: the phone's own
  /// estimate of what it may send, in kbit/s.
  final double? availableOutgoingKbps;

  /// RTCTransportStats bytesSent over the interval, in kbit/s: everything
  /// this phone put on the link, headers and repeats included.
  final double? sentKbps;

  /// RTCTransportStats bytesReceived over the interval, in kbit/s.
  final double? receivedKbps;

  /// Share of the other phone's sound packets that never arrived here over
  /// the interval, in percent: audio RTCInboundRtpStreamStats packetsLost
  /// over packetsLost plus packetsReceived.
  final double? audioLossInPct;

  /// Share of this phone's sound packets the other phone last reported
  /// lost, in percent: audio RTCRemoteInboundRtpStreamStats fractionLost
  /// (from its latest RTCP receiver report, RFC 3550 section 6.4.1).
  final double? audioLossOutPct;

  /// Audio RTCInboundRtpStreamStats jitter, in ms.
  final double? audioJitterMs;

  /// As [audioLossInPct], for the other phone's video. Packets recovered by a
  /// resend count as received, so this is what the resends did not repair.
  final double? videoLossInPct;

  /// Video RTCOutboundRtpStreamStats framesEncoded over the interval, per
  /// second.
  final double? videoSentFps;

  /// Video RTCInboundRtpStreamStats framesDecoded over the interval, per
  /// second.
  final double? videoDecodedFps;

  /// The sample as a report event's fields, numbers rounded for the record.
  Map<String, Object?> toJson() {
    double? r(double? v, [int places = 1]) =>
        v == null ? null : double.parse(v.toStringAsFixed(places));
    return {
      'seconds': r(seconds),
      'relayed': relayed,
      'round_trip_ms': r(roundTripMs, 0),
      'available_out_kbps': r(availableOutgoingKbps),
      'sent_kbps': r(sentKbps),
      'received_kbps': r(receivedKbps),
      'audio_loss_in_pct': r(audioLossInPct, 2),
      'audio_loss_out_pct': r(audioLossOutPct, 2),
      'audio_jitter_ms': r(audioJitterMs),
      'video_loss_in_pct': r(videoLossInPct, 2),
      'video_sent_fps': r(videoSentFps),
      'video_decoded_fps': r(videoDecodedFps),
    };
  }
}

/// Turns a call's statistics, read again and again, into one
/// [QualitySample] per interval. Keeps the counters of the reading before.
class QualityMeter {
  Map<String, num>? _before;
  DateTime? _at;

  /// The interval from the reading before to [reports], read at [now]; null
  /// for the first reading, which only sets the counters.
  QualitySample? sample(
    List<StatsReport> reports,
    DateTime now, {
    required bool relayed,
  }) {
    final byId = {for (final r in reports) r.id: r};
    final counters = <String, num>{};
    double? roundTrip;
    double? available;
    double? audioLossOut;
    double? audioJitter;
    void add(String key, Object? v) {
      if (v is num) {
        counters[key] = (counters[key] ?? 0) + v;
      }
    }

    for (final r in reports) {
      final v = r.values;
      final kind = v['kind'];
      switch (r.type) {
        case 'transport':
          add('sent', v['bytesSent']);
          add('received', v['bytesReceived']);
          final pair = byId[v['selectedCandidatePairId']]?.values;
          if (pair != null) {
            final rtt = pair['currentRoundTripTime'];
            final out = pair['availableOutgoingBitrate'];
            if (rtt is num) roundTrip = rtt * 1000;
            if (out is num) available = out / 1000;
          }
        case 'inbound-rtp':
          add('$kind.lost', v['packetsLost']);
          add('$kind.received', v['packetsReceived']);
          if (kind == 'video') add('video.decoded', v['framesDecoded']);
          final jitter = v['jitter'];
          if (kind == 'audio' && jitter is num) audioJitter = jitter * 1000;
        case 'outbound-rtp':
          if (kind == 'video') add('video.encoded', v['framesEncoded']);
        case 'remote-inbound-rtp':
          final lost = v['fractionLost'];
          if (kind == 'audio' && lost is num) audioLossOut = lost * 100;
      }
    }

    final before = _before;
    final at = _at;
    _before = counters;
    _at = now;
    if (before == null || at == null) {
      return null;
    }
    final seconds = now.difference(at).inMicroseconds / 1e6;
    if (seconds <= 0) {
      return null;
    }
    num? delta(String key) {
      final a = before[key];
      final b = counters[key];
      if (a == null || b == null || b < a) return null;
      return b - a;
    }

    double? kbps(String key) {
      final d = delta(key);
      return d == null ? null : d * 8 / 1000 / seconds;
    }

    double? perSecond(String key) {
      final d = delta(key);
      return d == null ? null : d / seconds;
    }

    double? lossPct(String kind) {
      final lost = delta('$kind.lost');
      final got = delta('$kind.received');
      if (lost == null || got == null || lost + got == 0) return null;
      return lost / (lost + got) * 100;
    }

    return QualitySample(
      seconds: seconds,
      relayed: relayed,
      roundTripMs: roundTrip,
      availableOutgoingKbps: available,
      sentKbps: kbps('sent'),
      receivedKbps: kbps('received'),
      audioLossInPct: lossPct('audio'),
      audioLossOutPct: audioLossOut,
      audioJitterMs: audioJitter,
      videoLossInPct: lossPct('video'),
      videoSentFps: perSecond('video.encoded'),
      videoDecodedFps: perSecond('video.decoded'),
    );
  }
}

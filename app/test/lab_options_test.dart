import 'package:flutter_test/flutter_test.dart';
import 'package:tremulator/src/lab_call.dart';

void main() {
  test('a field trial whose value holds several pairs joined by commas '
      'reaches libwebrtc whole (vas1, 2026-12-04: it was split in two)', () {
    const trial =
        'WebRTC-Bwe-ProbingConfiguration/probe_max_allocation:false,'
        'skip_if_est_larger_than_fraction_of_max:0.25/';
    final o = LabOptions.parse([
      '--server=http://s:1',
      '--name=bob',
      '--state=/s',
      '--out=/o',
      '--no-default-field-trials',
      '--webrtc-field-trial',
      trial,
      '--webrtc-field-trial',
      'WebRTC-VideoRateControl/alr_probing:true/',
    ]);
    expect(o.fieldTrials, [trial, 'WebRTC-VideoRateControl/alr_probing:true/']);
  });
}

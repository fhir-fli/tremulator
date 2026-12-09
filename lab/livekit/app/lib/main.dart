// The lab's LiveKit phone (docs/LIVEKIT-PLAN.md). One call through a
// LiveKit server, driven by the same flags and inputs as the tremulator
// app's lab mode (app/lib/src/lab_call.dart), logging the same events, so
// lab/gate2/calls.py measures both the same way:
//
// - `call-started` (the caller, as it joins), `waiting-for-call` (the
//   callee, once in the room with its media published), `signal-received`
//   (the callee, when the caller joins), `connected` (either, when the
//   other's sound is subscribed), `stats` (inbound-rtp per remote track,
//   every second), `call-ended` (the caller as it leaves; the callee when
//   the caller has left), `done`.
//
// The room's encryption is LiveKit's own end-to-end frame encryption with a
// shared key (`--key`), as its Flutter README and E2EEOptions.sharedKey
// describe. Without `--key` the call is not end-to-end encrypted (the
// eavesdropper check's known positive).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart';

void main(List<String> argv) {
  WidgetsFlutterBinding.ensureInitialized();
  final p = ArgParser()
    ..addFlag('lab')
    ..addOption('url', mandatory: true, help: 'ws://host:7880')
    ..addOption('token', mandatory: true, help: 'join token for this phone')
    ..addOption('name', mandatory: true)
    ..addOption('out', mandatory: true, help: 'JSON lines log, appended')
    ..addOption('peer', help: 'call (join after) this phone; else answer')
    ..addOption('call-s', defaultsTo: '60')
    ..addFlag('video', help: 'send a window or the screen as the picture')
    ..addOption('video-window', help: 'the exact title of the window sent')
    ..addFlag('audio', help: 'send the default microphone')
    ..addMultiOption(
      'audio-processing-off',
      allowed: ['echoCancellation', 'noiseSuppression', 'autoGainControl'],
    )
    ..addOption('key', help: 'shared end-to-end key; none: not encrypted')
    ..addFlag('listen-only', help: 'publish nothing (the eavesdropper)')
    ..addOption('stats-ms', defaultsTo: '1000')
    ..addOption('until-file', help: 'the callee stays until this file exists');
  final o = p.parse(argv);
  runApp(_LabApp(o));
}

class _LabApp extends StatefulWidget {
  const _LabApp(this.o);

  final ArgResults o;

  @override
  State<_LabApp> createState() => _LabAppState();
}

class _LabAppState extends State<_LabApp> {
  VideoTrack? _remote;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    final log = _Log(widget.o['out'] as String);
    try {
      await _run(widget.o, log, (t) => setState(() => _remote = t));
      log({'event': 'done'});
      log.close();
      exit(0);
    } catch (e, st) {
      log({'event': 'run-failed', 'error': '$e', 'stack': '$st'});
      log.close();
      exit(2);
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    // Dark grey, as the tremulator app: a still tells the window from the
    // bare screen.
    child: ColoredBox(
      color: const Color(0xFF303030),
      child: _remote == null
          ? const SizedBox.expand()
          : VideoTrackRenderer(_remote!),
    ),
  );
}

Future<void> _run(
  ArgResults o,
  _Log log,
  void Function(VideoTrack) show,
) async {
  final key = o['key'] as String?;
  final listenOnly = o['listen-only'] as bool;
  final caller = o['peer'] != null;
  // LiveKit's recommended room settings, as its Flutter README's example
  // sets them; everything else is the package's default.
  final keyProvider = key == null ? null : await BaseKeyProvider.create();
  if (keyProvider != null) {
    await keyProvider.setSharedKey(key!);
  }
  final room = Room(
    roomOptions: RoomOptions(
      adaptiveStream: true,
      dynacast: true,
      encryption: keyProvider == null
          ? null
          : E2EEOptions(keyProvider: keyProvider),
    ),
  );
  log({
    'event': 'livekit-options',
    'adaptive-stream': true,
    'dynacast': true,
    'e2ee': keyProvider != null,
    'listen-only': listenOnly,
    'key-options': keyProvider == null
        ? null
        : {
            'shared-key': keyProvider.options.sharedKey,
            'failure-tolerance': keyProvider.options.failureTolerance,
            'key-ring-size': keyProvider.options.keyRingSize,
            'discard-frame-when-cryptor-not-ready':
                keyProvider.options.discardFrameWhenCryptorNotReady,
          },
  });

  final tracks = listenOnly ? <LocalTrack>[] : await _media(o, log);

  final connected = Completer<void>();
  final callerJoined = Completer<void>();
  final ended = Completer<String>();
  final remoteTracks = <Track>[];
  final listener = room.createListener()
    ..on<ParticipantConnectedEvent>((e) {
      log({'event': 'participant-joined', 'who': e.participant.identity});
      if (!callerJoined.isCompleted) {
        callerJoined.complete();
      }
    })
    ..on<TrackSubscribedEvent>((e) {
      final t = e.track;
      remoteTracks.add(t);
      log({
        'event': 'remote-media',
        'who': e.participant.identity,
        'kind': t.kind.name,
        'source': e.publication.source.name,
        'encryption': e.publication.encryptionType.name,
      });
      if (t is VideoTrack) {
        show(t);
      }
      if (t is AudioTrack && !connected.isCompleted) {
        connected.complete();
      }
    })
    ..on<TrackSubscriptionExceptionEvent>((e) {
      log({'event': 'subscribe-failed', 'reason': '${e.reason}'});
    })
    ..on<TrackE2EEStateEvent>((e) {
      log({
        'event': 'e2ee-state',
        'who': e.participant.identity,
        'state': e.state.name,
      });
    })
    ..on<ParticipantDisconnectedEvent>((e) {
      log({'event': 'participant-left', 'who': e.participant.identity});
      if (!ended.isCompleted) {
        ended.complete('remote-hung-up');
      }
    })
    ..on<RoomDisconnectedEvent>((e) {
      log({'event': 'room-disconnected', 'reason': '${e.reason}'});
      if (!ended.isCompleted) {
        ended.complete('disconnected: ${e.reason}');
      }
    });

  if (caller) {
    log({'event': 'call-started', 'peer': o['peer']});
  }
  await room.connect(o['url'] as String, o['token'] as String);
  for (final t in tracks) {
    if (t is LocalAudioTrack) {
      await room.localParticipant!.publishAudioTrack(t);
    } else if (t is LocalVideoTrack) {
      await room.localParticipant!.publishVideoTrack(t);
    }
  }
  log({
    'event': 'joined',
    'published': [for (final t in tracks) t.kind.name],
  });
  // The eavesdropper joins a call already under way: no one joins after it.
  if (!caller && !listenOnly) {
    log({'event': 'waiting-for-call'});
    await callerJoined.future;
    log({'event': 'signal-received'});
  }
  await connected.future;
  log({'event': 'connected', 'route': 'livekit-server'});

  final every = Duration(milliseconds: int.parse(o['stats-ms'] as String));
  final stats = Timer.periodic(every, (_) async {
    try {
      final reports = <Map<String, Object?>>[];
      for (final t in remoteTracks) {
        for (final r in await t.receiver?.getStats() ?? <rtc.StatsReport>[]) {
          if (r.type == 'inbound-rtp') {
            reports.add({
              'type': r.type,
              'id': r.id,
              ...jsonDecode(jsonEncode(r.values, toEncodable: (v) => '$v'))
                  as Map<String, Object?>,
            });
          }
        }
      }
      log({'event': 'stats', 'reports': reports});
    } catch (e) {
      log({'event': 'stats-failed', 'error': '$e'});
    }
  });

  final String why;
  if (caller) {
    final callLength = Duration(seconds: int.parse(o['call-s'] as String));
    why = await Future.any([
      Future<String>.delayed(callLength, () => 'hung-up'),
      ended.future,
    ]);
  } else {
    why = await ended.future;
  }
  stats.cancel();
  if (caller) {
    await room.disconnect();
  }
  log({'event': 'call-ended', 'why': why});
  final untilFile = o['until-file'] as String?;
  if (!caller && untilFile != null) {
    while (!File(untilFile).existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    await room.disconnect();
  }
  await listener.dispose();
  for (final t in tracks) {
    await t.stop();
  }
}

/// The microphone with LiveKit's default processing (less any turned off),
/// and the picture: the window titled `--video-window`, or the whole
/// screen, published as a camera, as the tremulator app sends it.
Future<List<LocalTrack>> _media(ArgResults o, _Log log) async {
  final out = <LocalTrack>[];
  if (o['audio'] as bool) {
    final off = (o['audio-processing-off'] as List<String>).toSet();
    final audio = await LocalAudioTrack.create(
      AudioCaptureOptions(
        echoCancellation: !off.contains('echoCancellation'),
        noiseSuppression: !off.contains('noiseSuppression'),
        autoGainControl: !off.contains('autoGainControl'),
      ),
    );
    log({
      'event': 'audio-settings',
      'off': off.toList(),
      'settings': audio.mediaStreamTrack.getSettings(),
    });
    out.add(audio);
  }
  if (o['video'] as bool) {
    final title = o['video-window'] as String?;
    var source = '0';
    if (title != null) {
      final windows = await rtc.desktopCapturer.getSources(
        types: [rtc.SourceType.Window],
      );
      final match = [
        for (final w in windows)
          if (w.name == title) w,
      ];
      log({
        'event': 'video-source',
        'title': title,
        'windows': [
          for (final w in windows) {'id': w.id, 'name': w.name},
        ],
      });
      if (match.length != 1) {
        throw StateError('--video-window $title: ${match.length} windows');
      }
      source = match.single.id;
    }
    final stream = await rtc.navigator.mediaDevices.getDisplayMedia({
      'video': {
        'deviceId': {'exact': source},
        'mandatory': {'frameRate': 30.0},
      },
      'audio': false,
    });
    // ignore: invalid_use_of_internal_member, the lab sends a window as its camera; LiveKit's own constructors capture a camera or a screen share.
    final video = LocalVideoTrack(
      TrackSource.camera,
      stream,
      stream.getVideoTracks().first,
      // The default parameters are 720p at 16:9, the pattern's size.
      const CameraCaptureOptions(),
    );
    out.add(video);
  }
  log({
    'event': 'media',
    'tracks': [for (final t in out) t.kind.name],
  });
  return out;
}

/// JSON lines with the UTC time as `t`, flushed per line, as the
/// tremulator app's LabLog writes them.
class _Log {
  _Log(String path) : _out = File(path).openSync(mode: FileMode.append);

  final RandomAccessFile _out;

  void call(Map<String, Object?> event) {
    final line = jsonEncode({
      't': DateTime.now().toUtc().toIso8601String(),
      ...event,
    }, toEncodable: (v) => '$v');
    _out
      ..writeStringSync('$line\n')
      ..flushSync();
  }

  void close() => _out.closeSync();
}

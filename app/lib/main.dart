import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, kReleaseMode;
import 'package:flutter/widgets.dart';
import 'package:tremulator/src/lab_call.dart';
import 'package:tremulator/src/lab_host.dart';

/// `--lab ...` runs one measured call (see [LabOptions]); anything else
/// shows the placeholder until the screens exist. In a browser the
/// arguments come from the page's address (`?lab=&name=bob...`); on
/// Android from the launch (MainActivity.kt), which any app on the phone
/// can send, so a release build there ignores them.
void main(List<String> argv) {
  WidgetsFlutterBinding.ensureInitialized();
  final args = labArguments(argv);
  final refused =
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      kReleaseMode;
  if (args.contains('--lab') && !refused) {
    runApp(LabCallApp(LabOptions.parse(args)));
  } else {
    runApp(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: Text('tremulator: no screens yet')),
      ),
    );
  }
}

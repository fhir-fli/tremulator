package dev.fhirfli.tremulator

import android.os.Bundle
import android.util.Base64
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import org.json.JSONArray

/**
 * The lab starts one measured call over USB (lab/gate2/pixel_call.py):
 *
 *     adb shell am start -S -n dev.fhirfli.tremulator/.MainActivity --es lab <B64>
 *
 * where B64 is a JSON array of the app's lab arguments, base64-encoded so no
 * shell quoting touches them. "{files}" in an argument becomes the app's own
 * external files directory, which adb can read and write without root
 * (Context.getExternalFilesDir: no permission needed by the app). The Dart
 * side refuses lab arguments in a release build (main.dart).
 */
class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent?.hasExtra(LAB) == true) {
            // A call is measured with the screen on: a dimmed or locked
            // phone stops the camera.
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    override fun getDartEntrypointArgs(): List<String>? {
        val b64 = intent?.getStringExtra(LAB) ?: return super.getDartEntrypointArgs()
        val files = (getExternalFilesDir(null) ?: filesDir).absolutePath
        val a = JSONArray(String(Base64.decode(b64, Base64.DEFAULT), Charsets.UTF_8))
        return List(a.length()) { a.getString(it).replace("{files}", files) }
    }

    private companion object {
        const val LAB = "lab"
    }
}

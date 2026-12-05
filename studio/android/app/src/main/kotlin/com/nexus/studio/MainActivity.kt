package com.nexus.studio

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import com.nexus.runtime.RuntimePlugin
import com.nexus.studio.gl.GlSpikePlugin

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Register the Embedded Runtime plugin
        flutterEngine.plugins.add(RuntimePlugin())
        // Debug-only GL spike (rendering surface, separate from the proot runtime)
        flutterEngine.plugins.add(GlSpikePlugin())
    }
}

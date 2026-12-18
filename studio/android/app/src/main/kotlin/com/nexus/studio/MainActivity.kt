package com.nexus.studio

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import com.nexus.runtime.RuntimePlugin
import com.nexus.studio.gl.GlSpikePlugin
import com.nexus.studio.export.ProjectExportPlugin
import com.nexus.studio.gl.SceneGlPlugin

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Register the Embedded Runtime plugin
        flutterEngine.plugins.add(RuntimePlugin())
        // Debug-only GL spike (rendering surface, separate from the proot runtime).
        // BuildConfig is generated for both build types; release never registers
        // the com.nexus/gl_spike method channel.
        if (BuildConfig.DEBUG) {
            flutterEngine.plugins.add(GlSpikePlugin())
        }
        // Lightweight GL scene plugin for 3D scene view
        flutterEngine.plugins.add(SceneGlPlugin())
        // Zip a project and open the Android share sheet
        flutterEngine.plugins.add(ProjectExportPlugin())
    }
}

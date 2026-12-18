import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// Debug-only GL spike: shows a native OpenGL ES 2.0 rotating cube through a
/// Flutter [Texture] and prints live fps / PSS so low-end cost can be measured.
///
/// Rendering only. The proot runtime is not involved.
class GlSpikeScreen extends StatefulWidget {
  const GlSpikeScreen({super.key});

  @override
  State<GlSpikeScreen> createState() => _GlSpikeScreenState();
}

class _GlSpikeScreenState extends State<GlSpikeScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel('com.nexus/gl_spike');
  static const int _size = 512;

  int? _textureId;
  String? _error;
  String _stats = 'starting...';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      unawaited(_channel.invokeMethod<void>('pause').catchError((_) {}));
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_channel.invokeMethod<void>('resume').catchError((_) {}));
    }
  }

  Future<void> _start() async {
    try {
      final id = await _channel.invokeMethod<int>('create', {'size': _size});
      if (!mounted) return;
      setState(() => _textureId = id);
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() => _error = '${e.code}: ${e.message}');
    } on MissingPluginException {
      if (!mounted) return;
      setState(() => _error = 'GL spike plugin not available on this platform');
    }
  }

  Future<void> _poll() async {
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('stats');
      if (!mounted || m == null) return;
      final err = m['error'];
      final fps = (m['fps'] as num?)?.toStringAsFixed(1) ?? '?';
      final pssMb = ((m['pssKb'] as num?) ?? 0) / 1024;
      setState(() {
        _stats = 'GPU: ${m['glRenderer']}\n'
            'texture: ${m['size']}x${m['size']}\n'
            'frames: ${m['frames']}   fps: $fps\n'
            'app PSS: ${pssMb.toStringAsFixed(0)} MB'
            '${err == null ? '' : '\nERROR: $err'}';
      });
    } on PlatformException {
      // Ignore a single failed poll; the next tick retries.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    unawaited(_channel.invokeMethod<void>('dispose').catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final id = _textureId;
    return Scaffold(
      appBar: AppBar(title: const Text('GL spike (debug)')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: ColoredBox(
              color: Colors.black,
              child: _error != null
                  ? Center(child: Text(_error!, textAlign: TextAlign.center))
                  : id == null
                      ? const Center(child: CircularProgressIndicator())
                      : Texture(textureId: id),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            _stats,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
          const SizedBox(height: 8),
          Text(
            'Native GLES2 cube, 512x512, ~30 fps cap. '
            'Check fps and PSS on a low-end phone.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

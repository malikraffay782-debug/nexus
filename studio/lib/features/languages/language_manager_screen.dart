import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'language_catalog.dart';
import 'language_install_controller.dart';

class LanguageManagerScreen extends ConsumerStatefulWidget {
  const LanguageManagerScreen({super.key});

  @override
  ConsumerState<LanguageManagerScreen> createState() =>
      _LanguageManagerScreenState();
}

class _LanguageManagerScreenState extends ConsumerState<LanguageManagerScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(languageInstallControllerProvider).refresh());
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(languageInstallControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Languages')),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (controller.probeError case final error?)
              Text('Could not check runtime status: $error')
            else if (!controller.ready)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => context.go('/runtime'),
                  child: const Text(
                      'Initialize the runtime before installing languages'),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: controller.busy ? null : controller.refresh,
                child: const Text('Refresh status'),
              ),
            ),
            Text('Installable', style: Theme.of(context).textTheme.titleLarge),
            for (final option in languageCatalog)
              if (languageInstallers.containsKey(option.id))
                _InstallableCard(option: option, controller: controller),
            if (controller.waitingForNative)
              const Text(
                  'The native install has not exited. Retry becomes available after it finishes.'),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonal(
                onPressed: controller.ready && !controller.busy
                    ? controller.upgradeAll
                    : null,
                child: const Text('Upgrade all packages'),
              ),
            ),
            if (controller.upgradeNote case final note?) Text(note),
            const SizedBox(height: 16),
            Text('Catalog / Coming soon',
                style: Theme.of(context).textTheme.titleLarge),
            for (final option in languageCatalog)
              if (!languageInstallers.containsKey(option.id))
                _LanguageCard(
                  option: option,
                  children: const [
                    Chip(label: Text('Coming soon')),
                    Text('Option — installer not available yet'),
                  ],
                ),
          ],
        ),
      ),
    );
  }
}

class _InstallableCard extends StatelessWidget {
  const _InstallableCard({required this.option, required this.controller});

  final LanguageOption option;
  final LanguageInstallController controller;

  @override
  Widget build(BuildContext context) {
    final state = controller.stateOf(option.id);
    final label = switch (state) {
      LanguageInstallState.notInstalled => 'Not installed',
      LanguageInstallState.installing => 'Installing…',
      LanguageInstallState.installed => 'Installed',
      LanguageInstallState.failed => 'Failed',
      LanguageInstallState.timedOut => 'Timed out',
      LanguageInstallState.cancelled => 'Cancelled',
    };
    return _LanguageCard(
      option: option,
      children: [
        Chip(label: Text(label)),
        if (state == LanguageInstallState.installing)
          const LinearProgressIndicator()
        else if (state != LanguageInstallState.installed)
          FilledButton.tonal(
            onPressed: controller.ready && !controller.busy
                ? () => controller.install(option.id)
                : null,
            child: Text(state == LanguageInstallState.notInstalled
                ? 'Install'
                : 'Retry'),
          ),
        if (controller.detailOf(option.id) case final detail?) Text(detail),
      ],
    );
  }
}

class _LanguageCard extends StatelessWidget {
  const _LanguageCard({required this.option, required this.children});

  final LanguageOption option;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(option.name, style: Theme.of(context).textTheme.titleMedium),
            Text(option.description),
            ...children,
          ],
        ),
      ),
    );
  }
}

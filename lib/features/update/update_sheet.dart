import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'updater.dart';
import 'update.dart';
import '../../ui/language.dart';

class RequiredUpdateScreen extends ConsumerWidget {
  const RequiredUpdateScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(updateProvider);
    final controller = ref.read(updateProvider.notifier);
    final language = Localizations.localeOf(context).languageCode;
    String text(String en, String es) => language == 'es' ? es : en;
    final update = switch (state) {
      UpdateAvailable(:final update) || UpdateDownloading(:final update) || UpdateInstalling(:final update) => update,
      UpdateFailed(:final update) => update,
      _ => null,
    };
    final version =
        update?.version ??
        switch (state) {
          UpdateChecking(:final requiredVersion) => requiredVersion,
          UpdateFailed(:final requiredVersion) => requiredVersion,
          _ => null,
        };
    final error = state is UpdateFailed ? state.error : null;
    final message = switch (error?.code) {
      'INSTALL_PERMISSION' => text(
        'Allow installs from YouPipe in Android, then try again.',
        'Permite las instalaciones desde YouPipe en Android y vuelve a intentarlo.',
      ),
      'SIGNATURE_MISMATCH' => text(
        'Android rejected the update because its signing key differs from the installed copy.',
        'Android rechazó la actualización porque su firma es distinta a la de la app instalada.',
      ),
      'DOWNGRADE' => text('The APK build number is too low.', 'El número de compilación del APK es demasiado bajo.'),
      'NETWORK' => text('Check your connection and try again.', 'Revisa tu conexión y vuelve a intentarlo.'),
      'NO_APK' => text('The required APK is unavailable.', 'El APK requerido no está disponible.'),
      'UNVERIFIED' ||
      'HASH_MISMATCH' ||
      'INVALID_APK' => text('The APK could not be verified.', 'No se pudo verificar el APK.'),
      _ => error?.message,
    };
    final waiting = state is UpdateChecking || state is UpdateDownloading || state is UpdateInstalling;
    final notes = update == null ? '' : cleanReleaseNotes(update.release.notes);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                const Icon(Icons.system_update, size: 42),
                const SizedBox(height: 20),
                Text(
                  state is UpdateChecking && version == null
                      ? text('Checking version…', 'Comprobando versión…')
                      : text('Update required', 'Actualización obligatoria'),
                  style: Theme.of(context).textTheme.headlineSmall,
                  textAlign: TextAlign.center,
                ),
                if (version != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    text(
                      'Install version $version to keep using YouPipe.',
                      'Instala la versión $version para seguir usando YouPipe.',
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
                if (notes.isNotEmpty) ...[const SizedBox(height: 16), Text(notes)],
                if (message != null) ...[const SizedBox(height: 16), Text(message, textAlign: TextAlign.center)],
                const SizedBox(height: 24),
                if (waiting) ...[
                  LinearProgressIndicator(value: state is UpdateDownloading ? state.progress?.clamp(0, 1) : null),
                  if (state is UpdateDownloading) ...[
                    const SizedBox(height: 8),
                    Text(text('Downloading…', 'Descargando…'), textAlign: TextAlign.center),
                  ],
                  if (state is UpdateInstalling) ...[
                    const SizedBox(height: 8),
                    Text(
                      text('Confirm the installation in Android.', 'Confirma la instalación en Android.'),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ] else
                  FilledButton(
                    onPressed: update == null ? controller.checkRequired : () => controller.downloadAndInstall(update),
                    child: Text(
                      error != null ? context.vv('Try again') : text('Download and install', 'Descargar e instalar'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

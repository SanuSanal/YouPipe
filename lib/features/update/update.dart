import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers.dart';
import 'updater.dart';

final updaterProvider = Provider<Updater>((ref) => Updater());

final appInfoProvider = FutureProvider<AppInfo>((ref) => ref.watch(updaterProvider).appInfo());

sealed class UpdateState {
  const UpdateState();
}

class UpdateIdle extends UpdateState {
  const UpdateIdle();
}

class UpdateChecking extends UpdateState {
  const UpdateChecking([this.requiredVersion]);

  final String? requiredVersion;
}

class UpdateAvailable extends UpdateState {
  const UpdateAvailable(this.update);

  final AvailableUpdate update;
}

class UpdateDownloading extends UpdateState {
  const UpdateDownloading(this.update, {this.received = 0, this.total = 0});

  final AvailableUpdate update;
  final int received;
  final int total;

  double? get progress => total > 0 ? received / total : null;
}

class UpdateInstalling extends UpdateState {
  const UpdateInstalling(this.update);

  final AvailableUpdate update;
}

class UpdateFailed extends UpdateState {
  const UpdateFailed(this.error, {this.update, this.requiredVersion});

  final UpdateException error;

  /// The update being fetched or installed, so the sheet can offer a retry.
  final AvailableUpdate? update;
  final String? requiredVersion;
}

final updateProvider = NotifierProvider<UpdateController, UpdateState>(UpdateController.new);

class UpdateController extends Notifier<UpdateState> {
  CancelToken? _cancel;

  Updater get _updater => ref.read(updaterProvider);
  SharedPreferences get _prefs => ref.read(prefsProvider);

  @override
  UpdateState build() => _updater.configured ? const UpdateChecking() : const UpdateIdle();

  static const _requiredKey = 'requiredUpdateVersion';
  bool _checking = false;

  Future<void> checkRequired() async {
    if (!_updater.configured || _checking || state is UpdateDownloading || state is UpdateInstalling) return;
    _checking = true;
    String? required = _prefs.getString(_requiredKey);
    try {
      final installed = await _updater.appInfo();
      if (required != null && !isNewerVersion(required, installed.versionName)) {
        required = null;
        await _prefs.remove(_requiredKey);
      }
      if (required != null) state = UpdateChecking(required);
      final update = await _updater.check();
      if (update != null && (required == null || !isNewerVersion(required, update.version))) {
        await _prefs.setString(_requiredKey, update.version);
        state = UpdateAvailable(update);
      } else if (required != null) {
        state = UpdateFailed(UpdateException('NO_APK', 'Required release unavailable'), requiredVersion: required);
      } else {
        state = const UpdateIdle();
      }
    } on Object catch (error) {
      if (required == null) {
        state = const UpdateIdle();
      } else {
        state = UpdateFailed(
          error is UpdateException ? error : UpdateException('NETWORK', error.toString()),
          requiredVersion: required,
        );
      }
    } finally {
      _checking = false;
    }
  }

  /// Downloads, verifies and installs [update]. Errors end up in [UpdateFailed].
  Future<void> downloadAndInstall(AvailableUpdate update) async {
    if (state is UpdateDownloading || state is UpdateInstalling) return;
    final cancel = _cancel = CancelToken();
    state = UpdateDownloading(update);
    try {
      final path = await _updater.download(
        update,
        cancelToken: cancel,
        onProgress: (received, total) => state = UpdateDownloading(update, received: received, total: total),
      );
      state = UpdateInstalling(update);
      await _updater.install(path);
      state = const UpdateIdle();
    } on UpdateException catch (e) {
      state = e.code == 'CANCELLED' ? UpdateAvailable(update) : UpdateFailed(e, update: update);
    } on Object catch (e) {
      state = UpdateFailed(UpdateException('INSTALL_FAILED', e.toString()), update: update);
    } finally {
      if (identical(_cancel, cancel)) _cancel = null;
    }
  }

  void cancelDownload() => _cancel?.cancel();
}

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youpipe/features/update/updater.dart';
import 'package:youpipe/providers.dart';
import 'package:youpipe/features/update/update.dart';

const _apk = ReleaseAsset(name: 'YouPipe-v1.0.2-arm64-v8a.apk', url: '', size: 1);
const _release = AvailableUpdate(
  release: ReleaseInfo(tag: 'v1.0.2', notes: '', pageUrl: '', assets: [_apk]),
  apk: _apk,
);

class _ReleaseServer extends Updater {
  _ReleaseServer() : super(repository: 'example/YouPipe');
  String installed = '1.0.1';
  bool offline = false;
  Completer<AvailableUpdate?>? pending;

  @override
  Future<AppInfo> appInfo() async => AppInfo(versionName: installed, versionCode: 1, abis: const ['arm64-v8a']);

  @override
  Future<AvailableUpdate?> check() async {
    if (offline) throw UpdateException('NETWORK', 'Offline');
    if (pending case final check?) return check.future;
    return isNewerVersion(_release.version, installed) ? _release : null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a required version survives a restart offline and clears after updating', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final updater = _ReleaseServer();

    ProviderContainer session() => ProviderContainer.test(
      overrides: [prefsProvider.overrideWithValue(prefs), updaterProvider.overrideWithValue(updater)],
    );

    final first = session();
    final pending = updater.pending = Completer<AvailableUpdate?>();
    final check = first.read(updateProvider.notifier).checkRequired();
    await Future<void>.delayed(Duration.zero);
    expect(first.read(updateProvider), isA<UpdateChecking>());
    pending.complete(_release);
    await check;
    updater.pending = null;
    expect(first.read(updateProvider), isA<UpdateAvailable>());
    expect(prefs.getString('requiredUpdateVersion'), '1.0.2');

    updater.offline = true;
    final restarted = session();
    await restarted.read(updateProvider.notifier).checkRequired();
    expect((restarted.read(updateProvider) as UpdateFailed).requiredVersion, '1.0.2');

    updater.installed = '1.0.2';
    final updated = session();
    await updated.read(updateProvider.notifier).checkRequired();
    expect(updated.read(updateProvider), isA<UpdateIdle>());
    expect(prefs.containsKey('requiredUpdateVersion'), isFalse);
  });

  test('routine checks stay hidden after the visible startup check', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final updater = _ReleaseServer()..installed = _release.version;
    final session = ProviderContainer.test(
      overrides: [prefsProvider.overrideWithValue(prefs), updaterProvider.overrideWithValue(updater)],
    );
    expect(session.read(updateProvider), isA<UpdateChecking>());
    await session.read(updateProvider.notifier).checkRequired();
    final response = updater.pending = Completer<AvailableUpdate?>();
    final check = session.read(updateProvider.notifier).checkRequired();
    await Future<void>.delayed(Duration.zero);
    expect(session.read(updateProvider), isA<UpdateIdle>());
    response.complete(_release);
    await check;
    expect(session.read(updateProvider), isA<UpdateAvailable>());
  });
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youpipe/data/video_info.dart';
import 'package:youpipe/features/settings/settings_screen.dart';
import 'package:youpipe/features/update/update.dart';
import 'package:youpipe/features/update/update_sheet.dart';
import 'package:youpipe/features/update/updater.dart';
import 'package:youpipe/innertube/innertube.dart';
import 'package:youpipe/player/video_player_service.dart';
import 'package:youpipe/providers.dart';
import 'package:youpipe/ui/theme/yt_theme.dart';
import 'package:youpipe/ui/widgets/common.dart';

const _update = AvailableUpdate(
  release: ReleaseInfo(tag: 'v9.9.9', notes: '- Fixes', pageUrl: releasesPageUrl, assets: []),
  apk: ReleaseAsset(name: 'YouPipe-v9.9.9-arm64-v8a.apk', url: 'https://example.invalid/a.apk', size: 27000000),
);

/// Roboto from the Flutter SDK (the test font is much wider), so rows that overflow here overflow on a phone too.
Future<void> _loadRoboto() async {
  var dir = File(Platform.resolvedExecutable).parent;
  while (dir.path != dir.parent.path && !Directory('${dir.path}/material_fonts').existsSync()) {
    dir = dir.parent;
  }
  final fonts = Directory('${dir.path}/material_fonts');
  if (!fonts.existsSync()) return;
  final loader = FontLoader('Roboto');
  for (final f in ['roboto-regular', 'roboto-medium', 'roboto-bold']) {
    final file = File('${fonts.path}/$f.ttf');
    if (file.existsSync()) loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
}

class _AvailableUpdate extends UpdateController {
  @override
  UpdateState build() => const UpdateAvailable(_update);
}

class _FailedUpdate extends UpdateController {
  @override
  UpdateState build() => UpdateFailed(UpdateException('NETWORK', 'offline'), update: _update);
}

/// Text contrast (WCAG AA) and tap targets on screens that render without the network, in both themes. A light-mode
/// "Update" button once drew black text on black (2026-10-05).
void main() {
  late SharedPreferences prefs;

  setUpAll(_loadRoboto);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> pumpApp(
    WidgetTester tester,
    Brightness brightness,
    Widget home, {
    List overrides = const [],
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(990, 4000); // 360 dp wide: the narrowest common phone
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          innerTubeProvider.overrideWithValue(InnerTube()),
          videoInfoServiceProvider.overrideWithValue(VideoInfoService()),
          playerServiceProvider.overrideWithValue(VideoPlayerService(VideoInfoService())),
          ...overrides,
        ],
        child: MaterialApp(
          theme: buildYtTheme(brightness),
          home: home,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> expectAccessible(WidgetTester tester) async {
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  }

  for (final brightness in Brightness.values) {
    group(brightness.name, () {
      testWidgets('required update at large text sizes', (tester) async {
        await pumpApp(
          tester,
          brightness,
          const RequiredUpdateScreen(),
          overrides: [updateProvider.overrideWith(_AvailableUpdate.new)],
          textScale: 2,
        );
        expect(find.text('Download and install'), findsOneWidget);
        expect(find.text('Later'), findsNothing);
        await expectAccessible(tester);
      });

      testWidgets('required update after a failed download', (tester) async {
        await pumpApp(
          tester,
          brightness,
          const RequiredUpdateScreen(),
          overrides: [updateProvider.overrideWith(_FailedUpdate.new)],
        );
        expect(find.text('Try again'), findsOneWidget);
        await expectAccessible(tester);
      });

      testWidgets('settings', (tester) async {
        await pumpApp(tester, brightness, const SettingsScreen());
        expect(find.text('Manage all history'), findsOneWidget);
        await expectAccessible(tester);
      });

      testWidgets('error view', (tester) async {
        await pumpApp(
          tester,
          brightness,
          Scaffold(
            body: ErrorView(error: Exception('x'), onRetry: () {}),
          ),
        );
        await expectAccessible(tester);
      });
    });
  }
}

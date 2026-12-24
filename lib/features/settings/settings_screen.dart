import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../ui/language.dart';

import '../../providers.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../tv_companion/tv_companion_controller.dart';

/// Extra settings sections registered by later features (SponsorBlock, downloads, account, updates).
final settingsExtraSections = <Widget Function(BuildContext, WidgetRef)>[];

const _regions = {
  'US': 'United States',
  'GB': 'United Kingdom',
  'IE': 'Ireland',
  'IN': 'India',
  'CA': 'Canada',
  'AU': 'Australia',
  'DE': 'Germany',
  'FR': 'France',
  'ES': 'Spain',
  'BR': 'Brazil',
  'JP': 'Japan',
  'KR': 'South Korea',
  'AE': 'United Arab Emirates',
};

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final ctl = ref.read(settingsProvider.notifier);
    final tvCompanion = ref.watch(tvCompanionProvider);
    final c = context.yt;
    final languages = {
      AppLanguage.system: context.vv('Use device language'),
      AppLanguage.en: 'English',
      AppLanguage.es: 'Español',
    };
    Widget header(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        t,
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.textSecondary),
      ),
    );
    Future<T?> pick<T>(String title, Map<T, String> options, T selected) => showDialog<T>(
      context: context,
      builder: (d) => SimpleDialog(
        title: Text(title),
        children: [
          for (final e in options.entries)
            ChoiceTile(title: e.value, selected: e.key == selected, onTap: () => Navigator.pop(d, e.key)),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(context.vv('Settings')),
        leading: IconButton(onPressed: () => context.pop(), icon: const Icon(Symbols.arrow_back)),
      ),
      body: MaxContentWidth(
        child: ListView(
          children: [
            header(context.vv('General')),
            ListTile(
              title: Text(context.vv('Appearance')),
              subtitle: Text(switch (s.themeMode) {
                ThemeMode.system => context.vv('Use device theme'),
                ThemeMode.dark => context.vv('Dark theme'),
                ThemeMode.light => context.vv('Light theme'),
              }),
              onTap: () async {
                final m = await pick(context.vv('Appearance'), {
                  ThemeMode.system: context.vv('Use device theme'),
                  ThemeMode.dark: context.vv('Dark theme'),
                  ThemeMode.light: context.vv('Light theme'),
                }, s.themeMode);
                if (m != null) await ctl.update(s.copyWith(themeMode: m));
              },
            ),
            ListTile(
              title: Text(context.vv('Language')),
              subtitle: Text(languages[s.language]!),
              onTap: () async {
                final v = await pick(context.vv('Language'), languages, s.language);
                if (v != null) await ctl.setLanguage(v);
              },
            ),
            ListTile(
              title: Text(context.vv('Location')),
              subtitle: Text(context.vv(_regions[s.gl] ?? s.gl)),
              onTap: () async {
                final v = await pick(
                  context.vv('Location'),
                  _regions.map((code, name) => MapEntry(code, context.vv(name))),
                  s.gl,
                );
                if (v != null) await ctl.update(s.copyWith(gl: v));
              },
            ),
            SwitchListTile(
              title: Text(context.vv('Picture-in-picture')),
              subtitle: Text(context.vv('Keep watching in a small window when you leave the app')),
              value: s.pip,
              onChanged: (v) => ctl.update(s.copyWith(pip: v)),
            ),
            ListenableBuilder(
              listenable: tvCompanion,
              builder: (context, _) => SwitchListTile(
                title: Text(context.vv('TV companion')),
                value: tvCompanion.enabled,
                onChanged: tvCompanion.busy
                    ? null
                    : (value) async {
                        final saved = await tvCompanion.setEnabled(value);
                        if (!saved && context.mounted) {
                          showSnack(context, context.vv('Could not save TV companion setting'));
                        }
                      },
              ),
            ),
            const Divider(),
            // Autoplay is switched in the player, like YouTube (docs/playback.md).
            header(context.vv('Playback')),
            SwitchListTile(
              title: Text(context.vv('Swipe down to exit fullscreen')),
              value: s.swipeDownExitsFullscreen,
              onChanged: (v) => ctl.update(s.copyWith(swipeDownExitsFullscreen: v)),
            ),
            SwitchListTile(
              title: Text(context.vv('More videos')),
              subtitle: Text(context.vv('Show suggestions in fullscreen when swiping up or when a video ends')),
              value: s.fullscreenMoreVideos,
              onChanged: (v) => ctl.update(s.copyWith(fullscreenMoreVideos: v)),
            ),
            SwitchListTile(
              title: Text(context.vv('Resume where you left off')),
              value: s.resume,
              onChanged: (v) => ctl.update(s.copyWith(resume: v)),
            ),
            const Divider(),
            header(context.vv('Video quality preferences')),
            for (final q in VideoQualityPref.values)
              ChoiceTile(
                title: context.vv(q.label),
                subtitle: context.vv(q.description),
                selected: q == s.quality,
                onTap: () => ctl.update(s.copyWith(quality: q)),
              ),
            for (final section in settingsExtraSections) section(context, ref),
            const Divider(),
            header(context.vv('Manage all history')),
            SwitchListTile(
              title: Text(context.vv('Pause watch history')),
              value: !s.saveHistory,
              onChanged: (v) => ctl.update(s.copyWith(saveHistory: !v)),
            ),
            SwitchListTile(
              title: Text(context.vv('Pause search history')),
              value: !s.saveSearchHistory,
              onChanged: (v) => ctl.update(s.copyWith(saveSearchHistory: !v)),
            ),
            ListTile(
              title: Text(context.vv('Clear watch history')),
              onTap: () async {
                await ref.read(libraryProvider).clearHistory();
                if (context.mounted) showSnack(context, context.vv('Watch history cleared'));
              },
            ),
            ListTile(
              title: Text(context.vv('Clear search history')),
              onTap: () async {
                await ref.read(libraryProvider).clearSearches();
                if (context.mounted) showSnack(context, context.vv('Search history cleared'));
              },
            ),
            const Divider(),
            header(context.vv('About')),
            ListTile(
              title: Text(context.vv('Open source licenses')),
              onTap: () => showLicensePage(context: context, applicationName: 'YouPipe'),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              child: Text(
                context.vv('YouPipe is independent of YouTube and Google.'),
                style: TextStyle(color: c.textSecondary, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

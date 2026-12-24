import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../ui/language.dart';
import '../../ui/layout.dart';
import '../../ui/widgets/common.dart';
import '../../util/format.dart';
import 'dial_discovery.dart';
import 'lounge_client.dart';
import 'tv_companion_controller.dart';

final _tvVideoDetails = FutureProvider.autoDispose.family<({String? title, String? author}), String>((ref, id) async {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 6), receiveTimeout: const Duration(seconds: 6)));
  ref.onDispose(() => dio.close(force: true));
  final response = await dio.get<Map<String, dynamic>>(
    'https://www.youtube.com/oembed',
    queryParameters: {'url': 'https://www.youtube.com/watch?v=$id', 'format': 'json'},
  );
  return (title: response.data?['title'] as String?, author: response.data?['author_name'] as String?);
});

class TvCompanionButton extends ConsumerWidget {
  const TvCompanionButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (DeviceInfo.current.tv) return const SizedBox.shrink();
    final controller = ref.watch(tvCompanionProvider);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => !controller.enabled
          ? const SizedBox.shrink()
          : IconButton(
              tooltip: context.vv('TV companion'),
              icon: Icon(
                controller.connection == CompanionConnection.connected ? Symbols.connected_tv : Symbols.tv,
                size: 24,
              ),
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                useRootNavigator: true,
                isScrollControlled: true,
                useSafeArea: true,
                showDragHandle: true,
                constraints: const BoxConstraints(maxWidth: 600),
                builder: (_) => _TvCompanionSheet(controller: controller),
              ),
            ),
    );
  }
}

class _TvCompanionSheet extends StatefulWidget {
  const _TvCompanionSheet({required this.controller});

  final TvCompanionController controller;

  @override
  State<_TvCompanionSheet> createState() => _TvCompanionSheetState();
}

class _TvCompanionSheetState extends State<_TvCompanionSheet> {
  final _code = TextEditingController();
  String? _error;
  bool _searching = false;
  List<DialScreen>? _screens;

  Future<void> _discover() async {
    setState(() {
      _searching = true;
      _screens = null;
      _error = null;
    });
    try {
      final screens = await DialDiscovery.discover();
      if (!mounted) return;
      setState(() {
        _screens = screens;
        if (screens == null) _error = 'Connect to Wi-Fi to find TVs';
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not search for TVs');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _linkLocal(LinkedTv tv) async {
    if (!await widget.controller.linkDiscovered(tv) && mounted) {
      setState(() => _error = 'Could not link the TV. Check the code on the TV and try again.');
    }
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    setState(() => _error = null);
    final linked = await widget.controller.pair(_code.text);
    if (!mounted) return;
    if (linked) {
      _code.clear();
      FocusScope.of(context).unfocus();
    } else {
      setState(() => _error = 'Could not link the TV. Check the code on the TV and try again.');
    }
  }

  Future<void> _forget() async {
    setState(() => _error = null);
    if (!await widget.controller.forget() && mounted) {
      setState(() => _error = 'Could not unlink the TV.');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final tv = controller.tv;
      final playback = controller.playback;
      final connected = controller.connection == CompanionConnection.connected;
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.69),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          context.vv(playback == null ? 'TV companion' : 'Playing on TV'),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: context.vv('Close'),
                        icon: const Icon(Symbols.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  if (tv == null) ...[
                    OutlinedButton.icon(
                      onPressed: _searching || controller.busy ? null : _discover,
                      icon: const Icon(Symbols.wifi),
                      label: Text(context.vv(_searching ? 'Searching for TVs…' : 'Find TVs on Wi-Fi')),
                    ),
                    if (_screens case final screens?) ...[
                      if (screens.every((screen) => screen.tv == null))
                        Text(context.vv('No TV shared an active YouTube session')),
                      for (final screen in screens)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(screen.name),
                          subtitle: Text(context.vv(screen.status)),
                          trailing: screen.tv == null ? null : const Icon(Symbols.chevron_right),
                          onTap: screen.tv == null || controller.busy ? null : () => _linkLocal(screen.tv!),
                        ),
                    ],
                    const SizedBox(height: 12),
                    Text(context.vv('On the TV, open YouTube Settings → Link with TV code.')),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _code,
                      enabled: !controller.busy,
                      decoration: InputDecoration(labelText: context.vv('TV code')),
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.done,
                      enableSuggestions: false,
                      autocorrect: false,
                      enableIMEPersonalizedLearning: false,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(16)],
                      onSubmitted: (_) => _pair(),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: controller.busy ? null : _pair, child: Text(context.vv('Link TV'))),
                  ] else ...[
                    Text(tv.name, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 10),
                    if (playback != null && connected)
                      _TvControls(key: ValueKey(playback.videoId), playback: playback, controller: controller)
                    else
                      Text(
                        context.vv(switch (controller.connection) {
                          CompanionConnection.connected => 'Waiting for a video on the TV',
                          CompanionConnection.connecting => 'Connecting to TV…',
                          _ => 'TV unavailable. Open YouTube on the TV.',
                        }),
                      ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.end,
                      children: [
                        if (controller.connection == CompanionConnection.offline)
                          TextButton(onPressed: controller.reconnect, child: Text(context.vv('Retry'))),
                        TextButton(onPressed: controller.busy ? null : _forget, child: Text(context.vv('Unlink TV'))),
                      ],
                    ),
                  ],
                  if (_error case final error?) ...[
                    const SizedBox(height: 8),
                    Text(context.vv(error), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _TvControls extends ConsumerStatefulWidget {
  const _TvControls({super.key, required this.playback, required this.controller});

  final TvPlayback playback;
  final TvCompanionController controller;

  @override
  ConsumerState<_TvControls> createState() => _TvControlsState();
}

class _TvControlsState extends ConsumerState<_TvControls> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final playback = widget.playback;
    final meta = ref.watch(_tvVideoDetails(playback.videoId)).value;
    final duration = playback.duration;
    final total = duration?.inMilliseconds.toDouble() ?? 0;
    final progress = (_drag ?? playback.position.inMilliseconds.toDouble()).clamp(0.0, total);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: YtImage('https://i.ytimg.com/vi/${playback.videoId}/hqdefault.jpg', radius: 14),
        ),
        const SizedBox(height: 12),
        Text(
          meta?.title ?? context.vv('Video on TV'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (meta?.author case final author?) Text(author, maxLines: 1, overflow: TextOverflow.ellipsis),
        if (total > 0)
          Slider(
            value: progress,
            max: total,
            semanticFormatterCallback: (value) => formatDuration(Duration(milliseconds: value.round())),
            onChanged: (value) => setState(() => _drag = value),
            onChangeEnd: (value) {
              setState(() => _drag = null);
              widget.controller.send(TvCommand.seek, position: Duration(milliseconds: value.round()));
            },
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: context.vv('Previous'),
              onPressed: () => widget.controller.send(TvCommand.previous),
              icon: const Icon(Symbols.skip_previous),
            ),
            const SizedBox(width: 14),
            IconButton.filledTonal(
              tooltip: context.vv(playback.playing ? 'Pause' : 'Play'),
              onPressed: () => widget.controller.send(playback.playing ? TvCommand.pause : TvCommand.play),
              icon: Icon(playback.playing ? Symbols.pause : Symbols.play_arrow),
            ),
            const SizedBox(width: 14),
            IconButton(
              tooltip: context.vv('Next'),
              onPressed: () => widget.controller.send(TvCommand.next),
              icon: const Icon(Symbols.skip_next),
            ),
          ],
        ),
      ],
    );
  }
}

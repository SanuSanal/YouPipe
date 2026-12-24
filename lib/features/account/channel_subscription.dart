import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../innertube/models.dart';
import '../../providers.dart';
import '../../ui/language.dart';
import '../../ui/messenger.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/video_tiles.dart';
import 'account.dart';

class AccountChannelSubscription extends ConsumerStatefulWidget {
  const AccountChannelSubscription({super.key, required this.page, required this.channelId});

  final ChannelPage page;
  final String channelId;

  @override
  ConsumerState<AccountChannelSubscription> createState() => _AccountChannelSubscriptionState();
}

class _AccountChannelSubscriptionState extends ConsumerState<AccountChannelSubscription> {
  bool _busy = false;

  IconData _icon(ChannelBell? mode) => switch (mode) {
    ChannelBell.all => Symbols.notifications_active,
    ChannelBell.none => Symbols.notifications_off,
    _ => Symbols.notifications,
  };

  String _label(ChannelBell mode) => context.vv(switch (mode) {
    ChannelBell.all => 'All notifications',
    ChannelBell.personalized => 'Personalized notifications',
    ChannelBell.none => 'No channel notifications',
  });

  Future<void> _openControls(ChannelSubscription state) async {
    final auth = ref.read(authProvider).value;
    if (_busy || auth?.signedIn != true) return;
    final page = widget.page;
    ChannelBell? selection;
    if (state.subscribed) {
      final action = await showModalBottomSheet<(ChannelBell?,)>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (sheet) => SafeArea(
          top: false,
          child: ListView(
            shrinkWrap: true,
            children: [
              if (state.bellOptions.isNotEmpty)
                ListTile(title: Text(sheet.vv('Notifications'), style: Theme.of(sheet).textTheme.titleLarge)),
              for (final mode in ChannelBell.values.where(state.bellOptions.containsKey))
                ListTile(
                  leading: Icon(_icon(mode)),
                  title: Text(_label(mode)),
                  trailing: mode == state.bell ? const Icon(Symbols.check) : null,
                  onTap: () => Navigator.pop(sheet, (mode,)),
                ),
              if (state.canSubscribe)
                ListTile(
                  leading: const Icon(Symbols.person_remove),
                  title: Text(sheet.vv('Unsubscribe')),
                  onTap: () => Navigator.pop<(ChannelBell?,)>(sheet, (null,)),
                ),
            ],
          ),
        ),
      );
      if (!mounted || ref.read(authProvider).value != auth) return;
      if (action == null) return;
      selection = action.$1;
      if (selection == null) {
        if (!await confirmUnsubscribe(context, page.name)) return;
        if (!mounted || ref.read(authProvider).value != auth) return;
      } else if (selection == state.bell) {
        return;
      }
    }

    setState(() => _busy = true);
    final yt = ref.read(innerTubeProvider);
    try {
      if (selection == null) {
        await yt.subscribe(
          page.id,
          subscribe: !state.subscribed,
          params: state.subscribed ? state.unsubscribeParams : state.subscribeParams,
        );
      } else {
        await yt.setChannelBell(state.bellOptions[selection]!);
      }
      if (!mounted || ref.read(authProvider).value != auth) return;
      if (selection == null) {
        ref.invalidate(accountSubscriptionFeedProvider);
        ref.invalidate(accountSubscribedChannelsProvider);
      }
      final confirmation = await ref.refresh(channelProvider((channelId: widget.channelId, params: null)).future);
      if (!mounted || ref.read(authProvider).value != auth) return;
      final confirmed = confirmation.subscription;
      final success = selection == null ? confirmed?.subscribed == !state.subscribed : confirmed?.bell == selection;
      if (!success) showGlobalSnack(context.vv('YouTube did not confirm the change'));
    } catch (_) {
      if (mounted && ref.read(authProvider).value == auth) {
        showGlobalSnack(context.vv('Could not update the channel on YouTube'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authProvider);
    if (auth.isLoading) return const SizedBox(height: 36);
    if (auth.value?.signedIn != true) return SubscribeButton(widget.page.asItem);
    final state = widget.page.subscription;
    if (state == null || (!state.canSubscribe && state.bellOptions.isEmpty)) return const SizedBox.shrink();
    final colors = context.yt;
    final label = context.vv(state.subscribed ? 'Subscribed' : 'Subscribe');
    return FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: state.subscribed ? colors.chip : colors.subscribe,
        foregroundColor: state.subscribed ? colors.textPrimary : colors.onSubscribe,
      ),
      onPressed: _busy ? null : () => _openControls(state),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_busy)
            const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
          else if (state.subscribed && state.bellOptions.isNotEmpty)
            Icon(_icon(state.bell), size: 20, semanticLabel: state.bell == null ? null : _label(state.bell!)),
          if (_busy || (state.subscribed && state.bellOptions.isNotEmpty)) const SizedBox(width: 8),
          Text(label),
          if (state.subscribed) ...[const SizedBox(width: 4), const Icon(Symbols.expand_more, size: 18)],
        ],
      ),
    );
  }
}

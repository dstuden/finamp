import 'dart:async';

import 'package:finamp/components/themed_bottom_sheet.dart';
import 'package:finamp/extensions/localizations.dart';
import 'package:finamp/menus/components/menuEntries/menu_entry.dart';
import 'package:finamp/models/sync_play_models.dart';
import 'package:finamp/services/sync_play_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:get_it/get_it.dart';

const syncPlayMenuRouteName = "/sync-play-menu";

Future<void> showSyncPlayMenu(BuildContext context) => showThemedBottomSheet<void>(
  context: context,
  routeName: syncPlayMenuRouteName,
  minDraggableHeight: 0.3,
  buildSlivers: (context) => (
    MediaQuery.heightOf(context) * 0.4,
    [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 10.0, bottom: 8.0, left: 16.0, right: 16.0),
          child: Text(context.l10n.syncPlayTitle, style: Theme.of(context).textTheme.titleMedium),
        ),
      ),
      const SliverToBoxAdapter(child: _SyncPlayMenuEntries()),
    ],
  ),
);

class _SyncPlayMenuEntries extends ConsumerWidget {
  const _SyncPlayMenuEntries();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncPlayService = GetIt.instance<SyncPlayService>();
    void closeAndRun(Future<void> Function() action) {
      Navigator.of(context).pop();
      unawaited(action());
    }

    final group = ref.watch(syncPlayGroupProvider).valueOrNull;
    if (group != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: Icon(TablerIcons.users_group, color: Theme.of(context).colorScheme.primary),
            title: Text(group.groupName),
            subtitle: Text(group.participants.join(", ")),
          ),
          MenuEntry(
            icon: TablerIcons.logout,
            title: context.l10n.syncPlayLeaveGroup,
            onTap: () => closeAndRun(syncPlayService.leaveGroup),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final available in ref.watch(syncPlayAvailableGroupsProvider).valueOrNull ?? const <SyncPlayGroup>[])
          MenuEntry(
            icon: TablerIcons.users_group,
            title: available.groupName,
            onTap: () => closeAndRun(() => syncPlayService.joinGroup(available.groupId)),
          ),
        MenuEntry(
          icon: TablerIcons.plus,
          title: context.l10n.syncPlayNewGroup,
          onTap: () => closeAndRun(syncPlayService.createGroup),
        ),
      ],
    );
  }
}

import 'dart:async';

import 'package:finamp/components/themed_bottom_sheet.dart';
import 'package:finamp/extensions/localizations.dart';
import 'package:finamp/menus/components/menuEntries/menu_entry.dart';
import 'package:finamp/models/listen_together_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/listen_together_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:get_it/get_it.dart';

const listenTogetherMenuRouteName = "/listen-together-menu";

Future<void> showListenTogetherMenu(BuildContext context) => showThemedBottomSheet<void>(
  context: context,
  routeName: listenTogetherMenuRouteName,
  minDraggableHeight: 0.3,
  buildSlivers: (context) => (
    MediaQuery.heightOf(context) * 0.5,
    [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 10.0, bottom: 8.0, left: 16.0, right: 16.0),
          child: Text(context.l10n.listenTogetherTitle, style: Theme.of(context).textTheme.titleMedium),
        ),
      ),
      const SliverToBoxAdapter(child: _ListenTogetherMenuEntries()),
    ],
  ),
);

class _ListenTogetherMenuEntries extends ConsumerWidget {
  const _ListenTogetherMenuEntries();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = GetIt.instance<ListenTogetherService>();
    void closeAndRun(Future<void> Function() action) {
      Navigator.of(context).pop();
      unawaited(action());
    }

    final group = ref.watch(
      listenGroupProvider.select(
        (group) => group.valueOrNull == null ? null : (name: group.value!.name, members: group.value!.members),
      ),
    );
    if (group == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final available in ref.watch(listenGroupsProvider).valueOrNull ?? const <ListenGroupSummary>[])
            MenuEntry(
              icon: TablerIcons.users_group,
              title: available.name,
              onTap: () => closeAndRun(() => service.joinGroup(available.id)),
            ),
          MenuEntry(
            icon: TablerIcons.plus,
            title: context.l10n.listenTogetherNewGroup,
            onTap: () => closeAndRun(service.createGroup),
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: Icon(TablerIcons.users_group, color: Theme.of(context).colorScheme.primary),
          title: Text(group.name),
        ),
        for (final member in group.members)
          SwitchListTile(
            secondary: Icon(member.output ? TablerIcons.volume : TablerIcons.volume_off),
            title: Text(member.userName),
            subtitle: Text(member.deviceName),
            value: member.output,
            onChanged: member.connected || service.isMe(member)
                ? (output) => unawaited(service.setOutput(member, output))
                : null,
          ),
        MenuEntry(
          icon: TablerIcons.device_mobile,
          title: context.l10n.listenTogetherPlayHereOnly,
          onTap: () => closeAndRun(service.playHereOnly),
        ),
        const _OutputDelaySlider(),
        MenuEntry(
          icon: TablerIcons.logout,
          title: context.l10n.listenTogetherLeaveGroup,
          onTap: () => closeAndRun(service.leaveGroup),
        ),
      ],
    );
  }
}

class _OutputDelaySlider extends ConsumerStatefulWidget {
  const _OutputDelaySlider();

  @override
  ConsumerState<_OutputDelaySlider> createState() => _OutputDelaySliderState();
}

class _OutputDelaySliderState extends ConsumerState<_OutputDelaySlider> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final value = _dragging ?? ref.watch(finampSettingsProvider.listenOutputDelayMs).toDouble().clamp(-300.0, 500.0);
    return ListTile(
      leading: const Icon(TablerIcons.clock),
      title: Text(context.l10n.listenTogetherOutputDelay),
      trailing: Text(context.l10n.listenTogetherOutputDelayValue(value.round())),
      subtitle: Slider(
        min: -300,
        max: 500,
        divisions: 80,
        value: value,
        onChanged: (value) => setState(() => _dragging = value),
        onChangeEnd: (value) {
          FinampSetters.setListenOutputDelayMs(value.round());
          setState(() => _dragging = null);
        },
      ),
    );
  }
}

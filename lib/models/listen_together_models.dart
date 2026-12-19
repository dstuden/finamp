import 'package:json_annotation/json_annotation.dart';

import 'finamp_models.dart';
import 'jellyfin_models.dart';

part 'listen_together_models.g.dart';

@JsonEnum(fieldRename: FieldRename.pascal)
enum ListenTimelineState { stopped, starting, playing, paused }

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class ListenTimeline {
  ListenTimeline({
    required this.state,
    required this.playlistItemId,
    required this.positionTicks,
    required this.anchorUtc,
    required this.revision,
  });

  factory ListenTimeline.fromJson(Map<String, dynamic> json) => _$ListenTimelineFromJson(json);

  final ListenTimelineState state;
  final String? playlistItemId;
  final int positionTicks;
  final DateTime? anchorUtc;
  final int revision;

  int get positionMicros => positionTicks ~/ 10;

  int? get anchorMicros => anchorUtc?.microsecondsSinceEpoch;

  int positionMicrosAt(int serverMicros) {
    final anchor = anchorMicros;
    return state == ListenTimelineState.playing && anchor != null && serverMicros > anchor
        ? positionMicros + serverMicros - anchor
        : positionMicros;
  }
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false, converters: [BaseItemIdConverter()])
class ListenQueueEntry {
  ListenQueueEntry({required this.playlistItemId, required this.itemId, required this.runTimeTicks});

  factory ListenQueueEntry.fromJson(Map<String, dynamic> json) => _$ListenQueueEntryFromJson(json);

  final String playlistItemId;
  final BaseItemId itemId;
  final int runTimeTicks;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class ListenQueue {
  ListenQueue({required this.items, required this.repeatMode, required this.shuffle});

  factory ListenQueue.fromJson(Map<String, dynamic> json) => _$ListenQueueFromJson(json);

  final List<ListenQueueEntry> items;
  @JsonKey(fromJson: _loopModeFromJson)
  final FinampLoopMode repeatMode;
  final bool shuffle;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class ListenMember {
  ListenMember({
    required this.userId,
    required this.userName,
    required this.deviceId,
    required this.deviceName,
    required this.output,
    required this.connected,
  });

  factory ListenMember.fromJson(Map<String, dynamic> json) => _$ListenMemberFromJson(json);

  final String userId;
  final String userName;
  final String deviceId;
  final String deviceName;
  final bool output;
  final bool connected;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class ListenGroup {
  ListenGroup({
    required this.id,
    required this.name,
    required this.version,
    required this.queue,
    required this.timeline,
    required this.members,
  });

  factory ListenGroup.fromJson(Map<String, dynamic> json) => _$ListenGroupFromJson(json);

  final String id;
  final String name;
  final int version;
  final ListenQueue queue;
  final ListenTimeline timeline;
  final List<ListenMember> members;

  ListenGroup apply(ListenGroupUpdate update) => ListenGroup(
    id: id,
    name: name,
    version: update.version,
    queue: update.queue ?? queue,
    timeline: update.timeline ?? timeline,
    members: update.members ?? members,
  );

  int get currentIndex => queue.items.indexWhere((entry) => entry.playlistItemId == timeline.playlistItemId);
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class ListenGroupUpdate {
  ListenGroupUpdate({required this.version, this.timeline, this.queue, this.members});

  factory ListenGroupUpdate.fromJson(Map<String, dynamic> json) => _$ListenGroupUpdateFromJson(json);

  final int version;
  final ListenTimeline? timeline;
  final ListenQueue? queue;
  final List<ListenMember>? members;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class ListenGroupSummary {
  ListenGroupSummary({required this.id, required this.name});

  factory ListenGroupSummary.fromJson(Map<String, dynamic> json) => _$ListenGroupSummaryFromJson(json);

  final String id;
  final String name;
}

FinampLoopMode _loopModeFromJson(String mode) => FinampLoopMode.values.byName(mode.toLowerCase());

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class ServerUtcTime {
  ServerUtcTime({required this.requestReceptionTime, required this.responseTransmissionTime});

  factory ServerUtcTime.fromJson(Map<String, dynamic> json) => _$ServerUtcTimeFromJson(json);

  final DateTime requestReceptionTime;
  final DateTime responseTransmissionTime;
}

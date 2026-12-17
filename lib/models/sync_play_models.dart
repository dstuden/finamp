import 'package:json_annotation/json_annotation.dart';

import 'jellyfin_models.dart';

part 'sync_play_models.g.dart';

@JsonEnum(fieldRename: FieldRename.pascal)
enum SyncPlayQueueUpdateReason {
  newPlaylist,
  setCurrentItem,
  removeItems,
  moveItem,
  queue,
  queueNext,
  nextItem,
  previousItem,
  repeatMode,
  shuffleMode,
}

@JsonEnum(fieldRename: FieldRename.pascal)
enum SyncPlayRepeatMode { repeatOne, repeatAll, repeatNone }

@JsonEnum(fieldRename: FieldRename.pascal)
enum SyncPlayShuffleMode { sorted, shuffle }

@JsonEnum(fieldRename: FieldRename.pascal)
enum SyncPlayCommandType { unpause, pause, stop, seek }

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class SyncPlayGroup {
  SyncPlayGroup({required this.groupId, required this.groupName, required this.participants});

  factory SyncPlayGroup.fromJson(Map<String, dynamic> json) => _$SyncPlayGroupFromJson(json);

  final String groupId;
  final String groupName;
  final List<String> participants;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false, converters: [BaseItemIdConverter()])
class SyncPlayQueueItem {
  SyncPlayQueueItem({required this.itemId, required this.playlistItemId});

  factory SyncPlayQueueItem.fromJson(Map<String, dynamic> json) => _$SyncPlayQueueItemFromJson(json);

  final BaseItemId itemId;
  final String playlistItemId;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class SyncPlayQueue {
  SyncPlayQueue({
    required this.reason,
    required this.playlist,
    required this.playingItemIndex,
    required this.startPositionTicks,
    required this.shuffleMode,
    required this.repeatMode,
  });

  factory SyncPlayQueue.fromJson(Map<String, dynamic> json) => _$SyncPlayQueueFromJson(json);

  final SyncPlayQueueUpdateReason reason;
  final List<SyncPlayQueueItem> playlist;
  final int playingItemIndex;
  final int startPositionTicks;
  final SyncPlayShuffleMode shuffleMode;
  final SyncPlayRepeatMode repeatMode;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class SyncPlayCommand {
  SyncPlayCommand({
    required this.playlistItemId,
    required this.when,
    required this.positionTicks,
    required this.command,
  });

  factory SyncPlayCommand.fromJson(Map<String, dynamic> json) => _$SyncPlayCommandFromJson(json);

  final String playlistItemId;
  final DateTime when;
  final int positionTicks;
  final SyncPlayCommandType command;
}

@JsonSerializable(fieldRename: FieldRename.pascal, createToJson: false)
class SyncPlayUtcTime {
  SyncPlayUtcTime({required this.requestReceptionTime, required this.responseTransmissionTime});

  factory SyncPlayUtcTime.fromJson(Map<String, dynamic> json) => _$SyncPlayUtcTimeFromJson(json);

  final DateTime requestReceptionTime;
  final DateTime responseTransmissionTime;
}

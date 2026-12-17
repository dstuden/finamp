// GENERATED CODE - DO NOT MODIFY BY HAND

// ignore_for_file: deprecated_member_use_from_same_package, strict_raw_type

// dart format off


part of 'sync_play_models.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

SyncPlayGroup _$SyncPlayGroupFromJson(Map<String, dynamic> json) =>
    SyncPlayGroup(
      groupId: json['GroupId'] as String,
      groupName: json['GroupName'] as String,
      participants: (json['Participants'] as List<dynamic>)
          .map((e) => e as String)
          .toList(),
    );

SyncPlayQueueItem _$SyncPlayQueueItemFromJson(Map<String, dynamic> json) =>
    SyncPlayQueueItem(
      itemId: const BaseItemIdConverter().fromJson(json['ItemId'] as String),
      playlistItemId: json['PlaylistItemId'] as String,
    );

SyncPlayQueue _$SyncPlayQueueFromJson(Map<String, dynamic> json) =>
    SyncPlayQueue(
      reason: $enumDecode(_$SyncPlayQueueUpdateReasonEnumMap, json['Reason']),
      playlist: (json['Playlist'] as List<dynamic>)
          .map((e) => SyncPlayQueueItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      playingItemIndex: (json['PlayingItemIndex'] as num).toInt(),
      startPositionTicks: (json['StartPositionTicks'] as num).toInt(),
      shuffleMode: $enumDecode(
        _$SyncPlayShuffleModeEnumMap,
        json['ShuffleMode'],
      ),
      repeatMode: $enumDecode(_$SyncPlayRepeatModeEnumMap, json['RepeatMode']),
    );

const _$SyncPlayQueueUpdateReasonEnumMap = {
  SyncPlayQueueUpdateReason.newPlaylist: 'NewPlaylist',
  SyncPlayQueueUpdateReason.setCurrentItem: 'SetCurrentItem',
  SyncPlayQueueUpdateReason.removeItems: 'RemoveItems',
  SyncPlayQueueUpdateReason.moveItem: 'MoveItem',
  SyncPlayQueueUpdateReason.queue: 'Queue',
  SyncPlayQueueUpdateReason.queueNext: 'QueueNext',
  SyncPlayQueueUpdateReason.nextItem: 'NextItem',
  SyncPlayQueueUpdateReason.previousItem: 'PreviousItem',
  SyncPlayQueueUpdateReason.repeatMode: 'RepeatMode',
  SyncPlayQueueUpdateReason.shuffleMode: 'ShuffleMode',
};

const _$SyncPlayShuffleModeEnumMap = {
  SyncPlayShuffleMode.sorted: 'Sorted',
  SyncPlayShuffleMode.shuffle: 'Shuffle',
};

const _$SyncPlayRepeatModeEnumMap = {
  SyncPlayRepeatMode.repeatOne: 'RepeatOne',
  SyncPlayRepeatMode.repeatAll: 'RepeatAll',
  SyncPlayRepeatMode.repeatNone: 'RepeatNone',
};

SyncPlayCommand _$SyncPlayCommandFromJson(Map<String, dynamic> json) =>
    SyncPlayCommand(
      playlistItemId: json['PlaylistItemId'] as String,
      when: DateTime.parse(json['When'] as String),
      positionTicks: (json['PositionTicks'] as num).toInt(),
      command: $enumDecode(_$SyncPlayCommandTypeEnumMap, json['Command']),
    );

const _$SyncPlayCommandTypeEnumMap = {
  SyncPlayCommandType.unpause: 'Unpause',
  SyncPlayCommandType.pause: 'Pause',
  SyncPlayCommandType.stop: 'Stop',
  SyncPlayCommandType.seek: 'Seek',
};

SyncPlayUtcTime _$SyncPlayUtcTimeFromJson(Map<String, dynamic> json) =>
    SyncPlayUtcTime(
      requestReceptionTime: DateTime.parse(
        json['RequestReceptionTime'] as String,
      ),
      responseTransmissionTime: DateTime.parse(
        json['ResponseTransmissionTime'] as String,
      ),
    );

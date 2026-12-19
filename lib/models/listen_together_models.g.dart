// GENERATED CODE - DO NOT MODIFY BY HAND

// ignore_for_file: deprecated_member_use_from_same_package, strict_raw_type

// dart format off


part of 'listen_together_models.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ListenTimeline _$ListenTimelineFromJson(Map<String, dynamic> json) =>
    ListenTimeline(
      state: $enumDecode(_$ListenTimelineStateEnumMap, json['State']),
      playlistItemId: json['PlaylistItemId'] as String?,
      positionTicks: (json['PositionTicks'] as num).toInt(),
      anchorUtc: json['AnchorUtc'] == null
          ? null
          : DateTime.parse(json['AnchorUtc'] as String),
      revision: (json['Revision'] as num).toInt(),
    );

const _$ListenTimelineStateEnumMap = {
  ListenTimelineState.stopped: 'Stopped',
  ListenTimelineState.starting: 'Starting',
  ListenTimelineState.playing: 'Playing',
  ListenTimelineState.paused: 'Paused',
};

ListenQueueEntry _$ListenQueueEntryFromJson(Map<String, dynamic> json) =>
    ListenQueueEntry(
      playlistItemId: json['PlaylistItemId'] as String,
      itemId: const BaseItemIdConverter().fromJson(json['ItemId'] as String),
      runTimeTicks: (json['RunTimeTicks'] as num).toInt(),
    );

ListenQueue _$ListenQueueFromJson(Map<String, dynamic> json) => ListenQueue(
  items: (json['Items'] as List<dynamic>)
      .map((e) => ListenQueueEntry.fromJson(e as Map<String, dynamic>))
      .toList(),
  repeatMode: _loopModeFromJson(json['RepeatMode'] as String),
  shuffle: json['Shuffle'] as bool,
);

ListenMember _$ListenMemberFromJson(Map<String, dynamic> json) => ListenMember(
  userId: json['UserId'] as String,
  userName: json['UserName'] as String,
  deviceId: json['DeviceId'] as String,
  deviceName: json['DeviceName'] as String,
  output: json['Output'] as bool,
  connected: json['Connected'] as bool,
);

ListenGroup _$ListenGroupFromJson(Map<String, dynamic> json) => ListenGroup(
  id: json['Id'] as String,
  name: json['Name'] as String,
  version: (json['Version'] as num).toInt(),
  queue: ListenQueue.fromJson(json['Queue'] as Map<String, dynamic>),
  timeline: ListenTimeline.fromJson(json['Timeline'] as Map<String, dynamic>),
  members: (json['Members'] as List<dynamic>)
      .map((e) => ListenMember.fromJson(e as Map<String, dynamic>))
      .toList(),
);

ListenGroupUpdate _$ListenGroupUpdateFromJson(Map<String, dynamic> json) =>
    ListenGroupUpdate(
      version: (json['Version'] as num).toInt(),
      timeline: json['Timeline'] == null
          ? null
          : ListenTimeline.fromJson(json['Timeline'] as Map<String, dynamic>),
      queue: json['Queue'] == null
          ? null
          : ListenQueue.fromJson(json['Queue'] as Map<String, dynamic>),
      members: (json['Members'] as List<dynamic>?)
          ?.map((e) => ListenMember.fromJson(e as Map<String, dynamic>))
          .toList(),
    );

ListenGroupSummary _$ListenGroupSummaryFromJson(Map<String, dynamic> json) =>
    ListenGroupSummary(id: json['Id'] as String, name: json['Name'] as String);

ServerUtcTime _$ServerUtcTimeFromJson(Map<String, dynamic> json) =>
    ServerUtcTime(
      requestReceptionTime: DateTime.parse(
        json['RequestReceptionTime'] as String,
      ),
      responseTransmissionTime: DateTime.parse(
        json['ResponseTransmissionTime'] as String,
      ),
    );

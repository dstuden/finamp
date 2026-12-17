import 'dart:async';
import 'dart:collection';

import 'package:audio_service/audio_service.dart';
import 'package:chopper/chopper.dart';
import 'package:collection/collection.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/extensions/localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/sync_play_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/playon_service.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:rxdart/rxdart.dart';

final _syncPlayLogger = Logger("SyncPlayService");

final syncPlayGroupProvider = StreamProvider<SyncPlayGroup?>((ref) => GetIt.instance<SyncPlayService>().group);

final syncPlayAvailableGroupsProvider = FutureProvider.autoDispose<List<SyncPlayGroup>>(
  (ref) => GetIt.instance<JellyfinApiHelper>().getSyncPlayGroups(),
);

const _greedyTimeMeasurements = 3;
const _keptTimeMeasurements = 8;
const _greedyTimeSyncInterval = Duration(seconds: 1);
const _timeSyncInterval = Duration(seconds: 60);
const _maxDrift = Duration(milliseconds: 400);
const _driftCheckInterval = Duration(seconds: 1);
const _driftCorrectionCooldown = Duration(seconds: 3);
const _trackEndMargin = Duration(seconds: 2);
const _bufferingReportDelay = Duration(seconds: 1);
const _readyTimeout = Duration(seconds: 15);
const _restartingReasons = {
  SyncPlayQueueUpdateReason.newPlaylist,
  SyncPlayQueueUpdateReason.setCurrentItem,
  SyncPlayQueueUpdateReason.nextItem,
  SyncPlayQueueUpdateReason.previousItem,
};

Duration _fromTicks(int ticks) => Duration(microseconds: ticks ~/ 10);
int _toTicks(Duration duration) => duration.inMicroseconds * 10;

class SyncPlayService {
  final _jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();
  QueueService get _queueService => GetIt.instance<QueueService>();
  MusicPlayerBackgroundTask get _audioHandler => GetIt.instance<MusicPlayerBackgroundTask>();
  PlayOnService get _playOnService => GetIt.instance<PlayOnService>();

  final group = BehaviorSubject<SyncPlayGroup?>.seeded(null);
  bool get isActive => group.value != null;
  bool get wantsSocket => _pendingGroupName != null || FinampSettingsHelper.finampSettings.syncPlayGroupId != null;

  List<SyncPlayQueueItem> _playlist = const [];
  String? _playingItemId;
  SyncPlayRepeatMode _repeatMode = SyncPlayRepeatMode.repeatNone;

  Future<void> _pendingMessages = Future.value();
  int _latestQueueUpdate = 0;
  bool _restartPending = false;
  String? _pendingGroupName;
  bool _seedNewGroup = false;
  String? _announcedGroupId;
  final _offeredGroupIds = <String>{};

  (String, DateTime, int, SyncPlayCommandType)? _lastCommand;
  Timer? _scheduledCommand;
  int _preparation = 0;
  ({DateTime time, Duration position, Duration? duration})? _groupPlayback;
  Timer? _driftTimer;
  DateTime _lastDriftCorrection = DateTime.now();
  Timer? _bufferingTimer;
  bool _reportedBuffering = false;

  final _timeMeasurements = <({Duration offset, Duration delay})>[];
  Duration _timeOffset = Duration.zero;
  Timer? _timeSyncTimer;

  void initialize() {
    _playOnService.socketStates.distinct().listen(_onSocketState);
    _queueService.getCurrentTrackStream().listen(_onCurrentTrack);
    _audioHandler.playbackState.map((state) => state.processingState).distinct().listen(_onProcessingState);
    _audioHandler.playbackState.map((state) => state.playing).distinct().listen(_onPlaying);
    AppLifecycleListener(onShow: () => unawaited(_offerAvailableGroup()));
    unawaited(_offerAvailableGroup());
  }

  Future<void> createGroup() async {
    final user = await _jellyfinApiHelper.getUser();
    _pendingGroupName = GlobalSnackbar.requireL10n.syncPlayDefaultGroupName(user.name ?? "");
    await _joinWhenConnected();
  }

  Future<void> joinGroup(String groupId) async {
    FinampSetters.setSyncPlayGroupId(groupId);
    await _joinWhenConnected();
  }

  Future<void> leaveGroup() async {
    if (isActive) await _request("Leave");
    _forgetGroup();
  }

  void handleCommand(Map<String, dynamic> command) =>
      _enqueue("SyncPlayCommand", () => _applyCommand(SyncPlayCommand.fromJson(command)));

  void handleGroupUpdate(Map<String, dynamic> update) {
    final queueUpdate = update["Type"] == "PlayQueue" ? ++_latestQueueUpdate : _latestQueueUpdate;
    _enqueue("SyncPlayGroupUpdate", () => _applyGroupUpdate(update, queueUpdate));
  }

  Future<void> requestUnpause() => _playlist.isEmpty ? _seedGroupQueue(play: true) : _request("Unpause");

  Future<void> requestPause() => _request("Pause");

  Future<void> requestSeek(Duration position) => _request("Seek", {"PositionTicks": _toTicks(position)});

  Future<void> requestNext() => _request("NextItem", {"PlaylistItemId": _playingItemId});

  Future<void> requestPrevious({required bool restart}) =>
      restart ? requestSeek(Duration.zero) : _request("PreviousItem", {"PlaylistItemId": _playingItemId});

  Future<void> requestSkipBy(int offset) => requestSkipTo(_playingIndex + offset);

  Future<void> requestSkipTo(int index) async {
    if (index < 0 || index >= _playlist.length) return;
    await _request("SetPlaylistItem", {"PlaylistItemId": _playlist[index].playlistItemId});
  }

  Future<void> requestNewQueue(
    Iterable<BaseItemId> itemIds,
    int index,
    Duration position, {
    required bool shuffled,
    required FinampLoopMode loopMode,
    required bool play,
  }) async {
    final accepted = await _request("SetNewQueue", {
      "PlayingQueue": itemIds.toList(),
      "PlayingItemPosition": index,
      "StartPositionTicks": _toTicks(position),
    });
    if (!accepted) return;
    if (shuffled) await requestShuffle(true);
    if (loopMode != FinampLoopMode.none) await requestRepeatMode(loopMode);
    if (play) await _request("Unpause");
  }

  Future<void> requestQueue(List<BaseItemDto> items, {required bool next}) => _request("Queue", {
    "ItemIds": [for (final item in items) item.id],
    "Mode": next ? "QueueNext" : "Queue",
  });

  Future<void> requestRemove(Iterable<String> playlistItemIds) =>
      _request("RemoveFromPlaylist", {"PlaylistItemIds": playlistItemIds.toList()});

  Future<void> requestMove(String playlistItemId, int newIndex) =>
      _request("MovePlaylistItem", {"PlaylistItemId": playlistItemId, "NewIndex": newIndex});

  Future<void> requestRepeatMode(FinampLoopMode mode) => _request("SetRepeatMode", {
    "Mode": switch (mode) {
      FinampLoopMode.none => "RepeatNone",
      FinampLoopMode.one => "RepeatOne",
      FinampLoopMode.all => "RepeatAll",
    },
  });

  Future<void> requestShuffle(bool shuffled) => _request("SetShuffleMode", {"Mode": shuffled ? "Shuffle" : "Sorted"});

  Future<void> onQueueCompleted() async {
    _stopFollowingGroup();
    await _audioHandler.pauseLocally();
    if (_repeatMode == SyncPlayRepeatMode.repeatNone) {
      await requestSkipTo(0);
      await requestPause();
    } else {
      await requestNext();
    }
  }

  int get _playingIndex => _playlist.indexWhere((item) => item.playlistItemId == _playingItemId);

  void _enqueue(String type, Future<void> Function() handle) {
    _pendingMessages = _pendingMessages
        .then((_) => handle())
        .catchError(
          (Object error, StackTrace stackTrace) => _syncPlayLogger.severe("Failed to handle $type", error, stackTrace),
        );
  }

  Future<void> _joinWhenConnected() async {
    if (_playOnService.socketState == SocketState.connected) {
      await _sendPendingJoin();
    } else {
      await _playOnService.refreshListener();
    }
  }

  Future<void> _sendPendingJoin() async {
    if (_pendingGroupName case final groupName?) {
      _pendingGroupName = null;
      _seedNewGroup = true;
      if (!await _request("New", {"GroupName": groupName})) _seedNewGroup = false;
    } else if (FinampSettingsHelper.finampSettings.syncPlayGroupId case final groupId?) {
      await _queueService.initialQueueLoaded;
      try {
        await _jellyfinApiHelper.syncPlayRequest("Join", {"GroupId": groupId});
      } on ChopperHttpException catch (error) {
        _syncPlayLogger.warning("SyncPlay Join was refused: $error");
        _forgetGroup();
      } catch (error) {
        _syncPlayLogger.warning("SyncPlay Join failed: $error");
      }
    }
  }

  void _onSocketState(SocketState state) {
    switch (state) {
      case SocketState.connected:
        unawaited(_sendPendingJoin());
      case SocketState.disconnected:
        _detachFromGroup();
      case SocketState.connecting:
        break;
    }
  }

  Future<void> _applyGroupUpdate(Map<String, dynamic> update, int queueUpdate) async {
    final inGroup = isActive && update["GroupId"] == group.value!.groupId;
    switch (update) {
      case {"Type": "GroupJoined", "Data": final Map<String, dynamic> joined}:
        _onJoined(SyncPlayGroup.fromJson(joined));
        if (_seedNewGroup) {
          _seedNewGroup = false;
          await _seedGroupQueue(play: !_audioHandler.paused);
        }
      case {"Type": "UserJoined", "Data": final String user} when inGroup:
        GlobalSnackbar.message((context) => context.l10n.syncPlayUserJoined(user));
        unawaited(_refreshParticipants());
      case {"Type": "UserLeft", "Data": final String user} when inGroup:
        GlobalSnackbar.message((context) => context.l10n.syncPlayUserLeft(user));
        unawaited(_refreshParticipants());
      case {"Type": "PlayQueue", "Data": final Map<String, dynamic> queue} when inGroup:
        await _applyQueue(SyncPlayQueue.fromJson(queue), queueUpdate);
      case {"Type": "NotInGroup"} when isActive:
        await _sendPendingJoin();
      case {"Type": "GroupLeft"} when inGroup:
        _forgetGroup();
      case {"Type": "GroupDoesNotExist"}:
        _forgetGroup();
        GlobalSnackbar.message((context) => context.l10n.syncPlayGroupEnded);
      case {"Type": "LibraryAccessDenied"}:
        _forgetGroup();
        GlobalSnackbar.message((context) => context.l10n.syncPlayLibraryAccessDenied);
    }
  }

  void _onJoined(SyncPlayGroup joined) {
    if (_announcedGroupId != joined.groupId) {
      _announcedGroupId = joined.groupId;
      GlobalSnackbar.message((context) => context.l10n.syncPlayJoinedGroup(joined.groupName));
    }
    group.add(joined);
    if (FinampSettingsHelper.finampSettings.syncPlayGroupId != joined.groupId) {
      FinampSetters.setSyncPlayGroupId(joined.groupId);
    }
    _timeMeasurements.clear();
    unawaited(_measureTime());
  }

  Future<void> _refreshParticipants() async {
    final groupId = group.value?.groupId;
    try {
      final listed = (await _jellyfinApiHelper.getSyncPlayGroups()).firstWhereOrNull(
        (listed) => listed.groupId == groupId,
      );
      if (listed != null && group.value?.groupId == groupId) group.add(listed);
    } catch (error) {
      _syncPlayLogger.warning("Could not refresh SyncPlay participants: $error");
    }
  }

  void _detachFromGroup() {
    _stopFollowingGroup();
    _timeSyncTimer?.cancel();
    _playlist = const [];
    _playingItemId = null;
    _repeatMode = SyncPlayRepeatMode.repeatNone;
    _restartPending = false;
    _seedNewGroup = false;
    _lastCommand = null;
    _reportedBuffering = false;
    if (isActive) {
      group.add(null);
      _queueService.restoreLocalModes();
    }
  }

  void _forgetGroup() {
    if (FinampSettingsHelper.finampSettings.syncPlayGroupId != null) {
      FinampSetters.setSyncPlayGroupId(null);
    }
    _announcedGroupId = null;
    _detachFromGroup();
  }

  Future<void> _seedGroupQueue({required bool play}) async {
    final queue = _queueService.getQueue();
    if (queue.currentTrack == null) return;
    await requestNewQueue(
      queue.fullQueue.map((item) => item.baseItemId),
      queue.previousTracks.length,
      _audioHandler.playbackPosition,
      shuffled: false,
      loopMode: _queueService.loopMode,
      play: play,
    );
  }

  Future<void> _applyQueue(SyncPlayQueue update, int queueUpdate) async {
    _restartPending |= _restartingReasons.contains(update.reason);
    if (queueUpdate != _latestQueueUpdate) return;
    _repeatMode = update.repeatMode;
    _queueService.showSyncPlayModes(
      loopMode: switch (update.repeatMode) {
        SyncPlayRepeatMode.repeatNone => FinampLoopMode.none,
        SyncPlayRepeatMode.repeatOne => FinampLoopMode.one,
        SyncPlayRepeatMode.repeatAll => FinampLoopMode.all,
      },
      shuffled: update.shuffleMode == SyncPlayShuffleMode.shuffle,
    );
    final playing = update.playlist.elementAtOrNull(update.playingItemIndex);
    if (playing == null) {
      _stopFollowingGroup();
      _playlist = update.playlist;
      _playingItemId = null;
      _restartPending = false;
      await _audioHandler.pauseLocally();
      return;
    }
    final source = QueueItemSource.rawId(
      type: QueueItemSourceType.remoteClient,
      name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: group.value?.groupName),
      id: group.value?.groupId ?? "",
    );
    final (:items, :playerCurrent) = await _queueItems(update.playlist, update.playingItemIndex, source);
    if (queueUpdate != _latestQueueUpdate || !isActive) return;
    final restarts = _restartPending || playing.playlistItemId != _playingItemId;
    _restartPending = false;
    if (restarts) {
      _stopFollowingGroup();
      await _audioHandler.pauseLocally();
    }
    _playlist = update.playlist;
    final current = items[update.playingItemIndex];
    if (current == null) {
      _syncPlayLogger.warning("The group's current track is not available to this user");
      _playingItemId = null;
      return;
    }
    _playingItemId = playing.playlistItemId;
    final available = items.nonNulls.toList();
    await _queueService.mirrorSyncPlayQueue(
      available,
      playerCurrent: playerCurrent,
      currentIndex: available.indexOf(current),
      position: restarts ? _fromTicks(update.startPositionTicks) : null,
      source: source,
    );
    if (restarts) unawaited(_reportReadyWhenLoaded(++_preparation));
  }

  Future<({List<FinampQueueItem?> items, FinampQueueItem? playerCurrent})> _queueItems(
    List<SyncPlayQueueItem> playlist,
    int playingIndex,
    QueueItemSource source,
  ) async {
    final local = _queueService.getQueue().fullQueue;
    final playerCurrent =
        local.firstWhereOrNull((item) => item.id == _playingItemId) ?? _queueService.getCurrentTrack();
    final playlistItemIds = {for (final entry in playlist) entry.playlistItemId};
    final byId = {for (final item in local) item.id: item};
    final spare = <BaseItemId, Queue<FinampQueueItem>>{};
    for (final item in local) {
      if (!playlistItemIds.contains(item.id)) (spare[item.baseItemId] ??= Queue()).add(item);
    }
    final items = List<FinampQueueItem?>.filled(playlist.length, null);
    final playing = playlist[playingIndex];
    if (playerCurrent != null && (spare[playing.itemId]?.remove(playerCurrent) ?? false)) {
      items[playingIndex] = playerCurrent..id = playing.playlistItemId;
    }
    for (final (index, entry) in playlist.indexed) {
      items[index] ??=
          byId[entry.playlistItemId] ??
          switch (spare[entry.itemId]) {
            final candidates? when candidates.isNotEmpty => candidates.removeFirst()..id = entry.playlistItemId,
            _ => null,
          };
    }
    final missingIds = {
      for (final (index, entry) in playlist.indexed)
        if (items[index] == null) entry.itemId,
    };
    if (missingIds.isNotEmpty) {
      final fetched = {
        for (final item in await _jellyfinApiHelper.getItems(itemIds: missingIds.toList()) ?? <BaseItemDto>[])
          item.id: item,
      };
      for (final (index, entry) in playlist.indexed) {
        if (items[index] != null) continue;
        if (fetched[entry.itemId] case final item?) {
          items[index] = FinampQueueItem(item: await _queueService.generateMediaItem(item), source: source)
            ..id = entry.playlistItemId;
        } else {
          _syncPlayLogger.warning("Skipping group track ${entry.itemId}, it could not be loaded");
        }
      }
    }
    return (items: items, playerCurrent: playerCurrent);
  }

  Future<void> _applyCommand(SyncPlayCommand command) async {
    if (!isActive) return;
    if (command.command != SyncPlayCommandType.stop && command.playlistItemId != _playingItemId) {
      _syncPlayLogger.fine("Ignoring ${command.command} for ${command.playlistItemId}, playing $_playingItemId");
      return;
    }
    final key = (command.playlistItemId, command.when, command.positionTicks, command.command);
    if (key == _lastCommand && (command.command != SyncPlayCommandType.unpause || !_audioHandler.paused)) {
      return;
    }
    _lastCommand = key;
    _stopFollowingGroup();
    final position = _fromTicks(command.positionTicks);
    final startTime = command.when.subtract(_timeOffset);
    final delay = startTime.difference(DateTime.now());
    switch (command.command) {
      case SyncPlayCommandType.unpause:
        _preparation++;
        if (delay > Duration.zero) {
          if ((_audioHandler.playbackPosition - position).abs() > _maxDrift) {
            await _audioHandler.seekLocally(position);
          }
          if (_lastCommand != key) return;
          _scheduledCommand = Timer(delay, () => _followGroup(startTime, position));
        } else {
          await _audioHandler.seekLocally(position - delay);
          if (_lastCommand != key) return;
          _followGroup(startTime, position);
        }
      case SyncPlayCommandType.pause || SyncPlayCommandType.seek:
        await _runAt(delay, () async {
          await _audioHandler.pauseLocally();
          await _audioHandler.seekLocally(position);
          if (command.command == SyncPlayCommandType.seek) unawaited(_reportReadyWhenLoaded(++_preparation));
        });
      case SyncPlayCommandType.stop:
        await _runAt(delay, _audioHandler.pauseLocally);
    }
  }

  Future<void> _runAt(Duration delay, Future<void> Function() action) async {
    if (delay > Duration.zero) {
      _scheduledCommand = Timer(delay, () => unawaited(action()));
    } else {
      await action();
    }
  }

  void _followGroup(DateTime startTime, Duration position) {
    _groupPlayback = (time: startTime, position: position, duration: _audioHandler.trackDuration);
    _lastDriftCorrection = DateTime.now();
    _driftTimer ??= Timer.periodic(_driftCheckInterval, (_) => _correctDrift());
    unawaited(_audioHandler.playLocally());
  }

  void _stopFollowingGroup() {
    _scheduledCommand?.cancel();
    _driftTimer?.cancel();
    _driftTimer = null;
    _bufferingTimer?.cancel();
    _bufferingTimer = null;
    _groupPlayback = null;
  }

  Duration? _expectedPosition(DateTime now) {
    final playback = _groupPlayback;
    return playback == null ? null : playback.position + now.difference(playback.time);
  }

  void _correctDrift() {
    final now = DateTime.now();
    final expected = _expectedPosition(now);
    final duration = _groupPlayback?.duration;
    if (expected == null ||
        _audioHandler.paused ||
        _audioHandler.playbackState.value.processingState != AudioProcessingState.ready ||
        (duration != null && expected > duration - _trackEndMargin) ||
        now.difference(_lastDriftCorrection) < _driftCorrectionCooldown ||
        (_audioHandler.playbackPosition - expected).abs() <= _maxDrift) {
      return;
    }
    _syncPlayLogger.fine("Correcting drift of ${_audioHandler.playbackPosition - expected}");
    _lastDriftCorrection = now;
    unawaited(_audioHandler.seekLocally(expected));
  }

  void _onPlaying(bool playing) {
    if (!playing) {
      _driftTimer?.cancel();
      _driftTimer = null;
    } else if (_groupPlayback != null) {
      _driftTimer ??= Timer.periodic(_driftCheckInterval, (_) => _correctDrift());
    }
  }

  void _onCurrentTrack(FinampQueueItem? track) {
    final duration = _groupPlayback?.duration;
    final expected = _expectedPosition(DateTime.now());
    if (track == null || duration == null || expected == null || expected < duration - _trackEndMargin) return;
    final index = _playingIndex;
    if (index < 0 || index + 1 >= _playlist.length || _playlist[index + 1].playlistItemId != track.id) return;
    final finishedItemId = _playingItemId;
    _stopFollowingGroup();
    unawaited(_audioHandler.pauseLocally());
    unawaited(_request("NextItem", {"PlaylistItemId": finishedItemId}));
  }

  void _onProcessingState(AudioProcessingState state) {
    switch (state) {
      case AudioProcessingState.buffering || AudioProcessingState.loading when _groupPlayback != null:
        _bufferingTimer ??= Timer(_bufferingReportDelay, () {
          _stopFollowingGroup();
          _reportedBuffering = true;
          unawaited(_report("Buffering", isPlaying: true));
        });
      case AudioProcessingState.ready:
        _bufferingTimer?.cancel();
        _bufferingTimer = null;
        if (_reportedBuffering) {
          _reportedBuffering = false;
          unawaited(_report("Ready", isPlaying: true));
        }
      default:
        break;
    }
  }

  Future<void> _reportReadyWhenLoaded(int preparation) async {
    await _audioHandler.playbackState
        .firstWhere((state) => state.processingState == AudioProcessingState.ready)
        .timeout(
          _readyTimeout,
          onTimeout: () {
            _syncPlayLogger.warning("Track did not load in time, reporting ready anyway so the group can continue");
            return _audioHandler.playbackState.value;
          },
        );
    if (preparation == _preparation && isActive) await _report("Ready", isPlaying: false);
  }

  Future<bool> _report(String request, {required bool isPlaying}) => _request(request, {
    "When": DateTime.now().toUtc().add(_timeOffset).toIso8601String(),
    "PositionTicks": _toTicks(_audioHandler.playbackPosition),
    "IsPlaying": isPlaying,
    "PlaylistItemId": _playingItemId,
  });

  Future<void> _measureTime() async {
    _timeSyncTimer?.cancel();
    var measured = false;
    try {
      final sent = DateTime.now();
      final time = await _jellyfinApiHelper.getUtcTime();
      final received = DateTime.now();
      final offset =
          (time.requestReceptionTime.difference(sent) + time.responseTransmissionTime.difference(received)) ~/ 2;
      final delay = received.difference(sent) - time.responseTransmissionTime.difference(time.requestReceptionTime);
      _timeMeasurements.add((offset: offset, delay: delay));
      if (_timeMeasurements.length > _keptTimeMeasurements) _timeMeasurements.removeAt(0);
      final best = _timeMeasurements.reduce((fastest, next) => next.delay < fastest.delay ? next : fastest);
      _timeOffset = best.offset;
      measured = true;
      await _request("Ping", {"Ping": best.delay.inMilliseconds ~/ 2});
    } catch (error) {
      _syncPlayLogger.warning("Time sync failed: $error");
    }
    if (isActive) {
      _timeSyncTimer = Timer(
        measured && _timeMeasurements.length < _greedyTimeMeasurements ? _greedyTimeSyncInterval : _timeSyncInterval,
        () => unawaited(_measureTime()),
      );
    }
  }

  Future<void> _offerAvailableGroup() async {
    if (isActive ||
        wantsSocket ||
        FinampSettingsHelper.finampSettings.isOffline ||
        GetIt.instance<FinampUserHelper>().currentUser == null) {
      return;
    }
    try {
      for (final available in await _jellyfinApiHelper.getSyncPlayGroups()) {
        if (_offeredGroupIds.add(available.groupId)) {
          GlobalSnackbar.message(
            (context) => context.l10n.syncPlayGroupAvailable(available.groupName),
            action: (context) => SnackBarAction(
              label: context.l10n.syncPlayJoin,
              onPressed: () => unawaited(joinGroup(available.groupId)),
            ),
          );
          return;
        }
      }
    } catch (error) {
      _syncPlayLogger.warning("Could not list SyncPlay groups: $error");
    }
  }

  Future<bool> _request(String request, [Map<String, dynamic> body = const {}]) async {
    try {
      await _jellyfinApiHelper.syncPlayRequest(request, body);
      return true;
    } catch (error) {
      _syncPlayLogger.warning("SyncPlay $request failed: $error");
      return false;
    }
  }
}

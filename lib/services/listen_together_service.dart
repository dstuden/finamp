import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:collection/collection.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/extensions/localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/listen_together_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/listen_together_sync.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:rxdart/rxdart.dart';

final _listenTogetherServiceLogger = Logger("ListenTogetherService");

final listenGroupProvider = StreamProvider<ListenGroup?>((ref) => GetIt.instance<ListenTogetherService>().group);

final listenGroupsProvider = FutureProvider.autoDispose<List<ListenGroupSummary>>(
  (ref) => GetIt.instance<JellyfinApiHelper>().getListenGroups(),
);

class ListenTogetherService {
  static const _followInterval = Duration(milliseconds: 250);
  static const _ticksPerReport = 120;
  static const _clockBurst = 5;
  static const _clockBurstInterval = Duration(milliseconds: 500);
  static const _clockInterval = Duration(seconds: 60);
  static const _streamTimeout = Duration(seconds: 75);
  static const _requestTimeout = Duration(seconds: 10);
  static const _maxReconnectSeconds = 15;
  static const _readyTimeout = Duration(seconds: 10);
  static const _positionToleranceMicros = 20000;
  static const _trackChangeMicros = 1500000;
  static const _seekCooldownMicros = 2000000;

  final _jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();
  final _userHelper = GetIt.instance<FinampUserHelper>();
  QueueService get _queueService => GetIt.instance<QueueService>();
  MusicPlayerBackgroundTask get _audioHandler => GetIt.instance<MusicPlayerBackgroundTask>();

  final group = BehaviorSubject<ListenGroup?>.seeded(null);
  bool get isActive => group.value != null;

  final _clock = ClockSync();
  final _corrector = DriftCorrector();
  final _offeredGroupIds = <String>{};
  Future<void> _pendingEvents = Future.value();
  HttpClient? _http;
  StreamSubscription<ServerSentEvent>? _events;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  Timer? _clockTimer;
  int _clockGeneration = 0;
  bool _clockRunning = false;
  Timer? _followTimer;
  Timer? _startTimer;
  int _followGeneration = 0;
  int? _followingRevision;
  int? _preparedRevision;
  bool _silent = false;
  bool _seeking = false;
  bool _measureSeek = false;
  int _lastSeekMicros = -_seekCooldownMicros;
  int _errorSumMicros = 0;
  int _errorSamples = 0;

  void initialize() {
    AppLifecycleListener(onShow: _onShow);
    if (FinampSettingsHelper.finampSettings.listenGroupId != null) {
      unawaited(_connect());
    } else {
      unawaited(_offerAvailableGroup());
    }
  }

  Future<void> createGroup() async {
    final seed = _seedBody(play: !_audioHandler.paused);
    final user = await _jellyfinApiHelper.getUser();
    final created = await _jellyfinApiHelper.createListenGroup(
      GlobalSnackbar.requireL10n.listenTogetherDefaultGroupName(user.name ?? ""),
    );
    if (seed == null) return _start(created);
    await _jellyfinApiHelper.listenGroupCommand(created.id, "Queue", seed);
    await _start(await _jellyfinApiHelper.getListenGroup(created.id));
  }

  Future<void> joinGroup(String groupId) async => _start(await _jellyfinApiHelper.joinListenGroup(groupId));

  Future<void> leaveGroup() async {
    final groupId = group.value?.id;
    _forgetGroup();
    if (groupId != null) {
      try {
        await _jellyfinApiHelper.listenGroupCommand(groupId, "Leave");
      } catch (error) {
        _listenTogetherServiceLogger.warning("Leaving the group failed: $error");
      }
    }
  }

  void reconnect() {
    if (isActive) unawaited(_connect());
  }

  Future<void> setOutput(ListenMember member, bool output) =>
      _command("Output", {"UserId": member.userId, "DeviceId": member.deviceId, "Output": output});

  Future<void> playHereOnly() async {
    for (final member in group.value?.members ?? const <ListenMember>[]) {
      final here = isMe(member);
      if (member.output != here) await setOutput(member, here);
    }
  }

  Future<void> requestUnpause() async {
    if (group.value?.queue.items.isNotEmpty ?? false) {
      await _command("Play");
    } else if (_seedBody(play: true) case final seed?) {
      await _command("Queue", seed);
    }
  }

  Future<void> requestPause() => _command("Pause");

  Future<void> requestSeek(Duration position) => _command("Seek", {"PositionTicks": position.inMicroseconds * 10});

  Future<void> requestNext() => _step("Next");

  Future<void> requestPrevious({required bool restart}) => restart ? requestSeek(Duration.zero) : _step("Previous");

  Future<void> requestSkipBy(int offset) => requestSkipTo((_audioHandler.queueIndex ?? 0) + offset);

  Future<void> requestSkipTo(int localIndex) async {
    final sequence = _audioHandler.sequenceState.sequence;
    if (localIndex < 0 || localIndex >= sequence.length) return;
    await _command("SkipTo", {"PlaylistItemId": (sequence[localIndex].tag as FinampQueueItem).id});
  }

  Future<void> requestNewQueue(
    Iterable<BaseItemId> itemIds,
    int index,
    Duration position, {
    required bool shuffled,
    required FinampLoopMode loopMode,
    required bool play,
  }) => _command("Queue", _queueBody(itemIds, index, position, shuffled: shuffled, loopMode: loopMode, play: play));

  Future<void> requestEnqueue(List<BaseItemDto> items, {required bool next}) => _command("Enqueue", {
    "ItemIds": [for (final item in items) item.id],
    "Next": next,
  });

  Future<void> requestRemove(Iterable<String> playlistItemIds) =>
      _command("Remove", {"PlaylistItemIds": playlistItemIds.toList()});

  Future<void> requestMove(String playlistItemId, int localIndex) {
    final local = [for (final source in _audioHandler.sequenceState.sequence) (source.tag as FinampQueueItem).id]
      ..remove(playlistItemId);
    final server = [for (final entry in group.value?.queue.items ?? const <ListenQueueEntry>[]) entry.playlistItemId]
      ..remove(playlistItemId);
    final before = localIndex < local.length ? server.indexOf(local[localIndex]) : -1;
    return _command("Move", {"PlaylistItemId": playlistItemId, "NewIndex": before < 0 ? server.length : before});
  }

  Future<void> requestRepeatMode(FinampLoopMode mode) => _command("Repeat", {"Mode": mode.name});

  Future<void> requestShuffle(bool shuffled) => _command("Shuffle", {"Enabled": shuffled});

  int get _outputDelayMicros => FinampSettingsHelper.finampSettings.listenOutputDelayMs * 1000;

  int get _serverMicros => _clock.serverMicrosAt(_clock.monotonicMicros);

  bool isMe(ListenMember member) =>
      member.deviceId == _userHelper.deviceId && member.userId == _userHelper.currentUser?.id;

  Future<void> _start(ListenGroup joined) async {
    FinampSetters.setListenGroupId(joined.id);
    GlobalSnackbar.message((context) => context.l10n.listenTogetherJoinedGroup(joined.name));
    _enqueue(() => _applyGroup(joined, queueChanged: true));
    await _connect();
  }

  void _forgetGroup() {
    if (FinampSettingsHelper.finampSettings.listenGroupId != null) FinampSetters.setListenGroupId(null);
    _disconnect();
    _stopClock();
    _stopFollowing();
    _followGeneration++;
    _preparedRevision = null;
    if (_silent) {
      _silent = false;
      _audioHandler.showGroupPlayback(null);
    }
    if (isActive) {
      group.add(null);
      _queueService.restoreLocalModes();
    }
  }

  void _onShow() {
    _checkClock();
    if (isActive) {
      if (_events == null) unawaited(_connect());
    } else {
      unawaited(_offerAvailableGroup());
    }
  }

  void _enqueue(Future<void> Function() handle) {
    _pendingEvents = _pendingEvents
        .then((_) => handle())
        .catchError(
          (Object error, StackTrace stackTrace) =>
              _listenTogetherServiceLogger.severe("Failed to apply a group change", error, stackTrace),
        );
  }

  Future<void> _connect({bool rejoin = true}) async {
    _disconnect();
    final groupId = FinampSettingsHelper.finampSettings.listenGroupId;
    final user = _userHelper.currentUser;
    if (groupId == null || user == null) return;
    final http = _http = HttpClient()..connectionTimeout = _requestTimeout;
    try {
      final request = await http.getUrl(Uri.parse("${user.baseURL}/ListenTogether/Groups/$groupId/Events"));
      _userHelper.authorizationHeaders.forEach(request.headers.set);
      request.headers.set(HttpHeaders.acceptHeader, "text/event-stream");
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode == HttpStatus.notFound || response.statusCode == HttpStatus.forbidden) {
        if (rejoin && await _rejoin(groupId)) return await _connect(rejoin: false);
        _forgetGroup();
        GlobalSnackbar.message((context) => context.l10n.listenTogetherGroupEnded);
        return;
      }
      if (response.statusCode != HttpStatus.ok) throw HttpException("Status ${response.statusCode}");
      _reconnectAttempts = 0;
      _events =
          parseServerSentEvents(
            response.transform(utf8.decoder).transform(const LineSplitter()).timeout(_streamTimeout),
          ).listen(
            (event) => event.event == "Replaced" ? _onReplaced() : _enqueue(() => _onEvent(event)),
            onError: _onStreamEnded,
            onDone: _onStreamEnded,
            cancelOnError: true,
          );
    } catch (error) {
      if (identical(http, _http)) {
        _listenTogetherServiceLogger.warning("Group stream failed: $error");
        _scheduleReconnect();
      }
    }
  }

  Future<bool> _rejoin(String groupId) async {
    try {
      await _jellyfinApiHelper.joinListenGroup(groupId);
      return true;
    } catch (error) {
      _listenTogetherServiceLogger.info("Could not rejoin group $groupId: $error");
      return false;
    }
  }

  void _onReplaced() {
    _disconnect();
    GlobalSnackbar.message((context) => context.l10n.listenTogetherReplaced);
  }

  void _onStreamEnded([Object? error]) {
    _events = null;
    _scheduleReconnect();
  }

  void _disconnect() {
    _reconnectTimer?.cancel();
    unawaited(_events?.cancel());
    _events = null;
    _http?.close(force: true);
    _http = null;
  }

  void _scheduleReconnect() {
    if (FinampSettingsHelper.finampSettings.listenGroupId == null) return;
    _reconnectTimer?.cancel();
    final seconds = 1 << _reconnectAttempts.clamp(0, 4);
    _reconnectAttempts++;
    _reconnectTimer = Timer(Duration(seconds: seconds.clamp(1, _maxReconnectSeconds)), () => unawaited(_connect()));
  }

  Future<void> _onEvent(ServerSentEvent event) async {
    switch (event.event) {
      case "Snapshot":
        await _applyGroup(ListenGroup.fromJson(jsonDecode(event.data) as Map<String, dynamic>), queueChanged: true);
      case "Update":
        final current = group.value;
        if (current == null) return;
        final update = ListenGroupUpdate.fromJson(jsonDecode(event.data) as Map<String, dynamic>);
        if (update.version <= current.version) return;
        if (update.version != current.version + 1) {
          unawaited(_connect());
          return;
        }
        await _applyGroup(current.apply(update), queueChanged: update.queue != null);
    }
  }

  Future<void> _applyGroup(ListenGroup next, {required bool queueChanged}) async {
    if (FinampSettingsHelper.finampSettings.listenGroupId != next.id) return;
    final previous = group.value;
    group.add(next);
    if (previous != null && !identical(previous.members, next.members)) {
      _announceMembers(previous.members, next.members);
    }
    if (queueChanged) {
      _queueService.showGroupModes(loopMode: next.queue.repeatMode, shuffled: next.queue.shuffle);
      try {
        await _mirrorQueue(next);
      } catch (error) {
        _listenTogetherServiceLogger.warning("Could not load the group queue, reconnecting: $error");
        _disconnect();
        _scheduleReconnect();
        return;
      }
    }
    await _follow(next);
  }

  void _announceMembers(List<ListenMember> before, List<ListenMember> after) {
    final beforeUsers = before.map((member) => member.userName).toSet();
    final afterUsers = after.map((member) => member.userName).toSet();
    for (final user in afterUsers.difference(beforeUsers)) {
      GlobalSnackbar.message((context) => context.l10n.listenTogetherUserJoined(user));
    }
    for (final user in beforeUsers.difference(afterUsers)) {
      GlobalSnackbar.message((context) => context.l10n.listenTogetherUserLeft(user));
    }
  }

  Future<void> _mirrorQueue(ListenGroup next) async {
    final entries = next.queue.items;
    if (entries.isEmpty) {
      _stopFollowing();
      await _audioHandler.pauseLocally();
      return;
    }
    final currentIndex = max(0, next.currentIndex);
    final source = QueueItemSource.rawId(
      type: QueueItemSourceType.remoteClient,
      name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: next.name),
      id: next.id,
    );
    final (:items, :playerCurrent) = await _queueItems(entries, currentIndex, source);
    final current = items[currentIndex];
    final available = items.nonNulls.toList();
    if (available.isEmpty) return;
    await _queueService.mirrorGroupQueue(
      available,
      playerCurrent: playerCurrent,
      currentIndex: current == null ? 0 : available.indexOf(current),
      source: source,
    );
  }

  Future<({List<FinampQueueItem?> items, FinampQueueItem? playerCurrent})> _queueItems(
    List<ListenQueueEntry> entries,
    int currentIndex,
    QueueItemSource source,
  ) async {
    final local = _queueService.getQueue().fullQueue;
    final playerCurrent = _queueService.getCurrentTrack();
    final entryIds = {for (final entry in entries) entry.playlistItemId};
    final byId = {for (final item in local) item.id: item};
    final spare = <BaseItemId, Queue<FinampQueueItem>>{};
    for (final item in local) {
      if (!entryIds.contains(item.id)) (spare[item.baseItemId] ??= Queue()).add(item);
    }
    final items = List<FinampQueueItem?>.filled(entries.length, null);
    final current = entries[currentIndex];
    if (playerCurrent != null && (spare[current.itemId]?.remove(playerCurrent) ?? false)) {
      items[currentIndex] = playerCurrent..id = current.playlistItemId;
    }
    for (final (index, entry) in entries.indexed) {
      items[index] ??=
          byId[entry.playlistItemId] ??
          switch (spare[entry.itemId]) {
            final candidates? when candidates.isNotEmpty => candidates.removeFirst()..id = entry.playlistItemId,
            _ => null,
          };
    }
    final missingIds = {
      for (final (index, entry) in entries.indexed)
        if (items[index] == null) entry.itemId,
    };
    if (missingIds.isNotEmpty) {
      final fetched = {
        for (final item
            in await _jellyfinApiHelper.getItems(itemIds: missingIds.toList()).timeout(_requestTimeout) ??
                <BaseItemDto>[])
          item.id: item,
      };
      for (final (index, entry) in entries.indexed) {
        if (items[index] != null) continue;
        if (fetched[entry.itemId] case final item?) {
          items[index] = FinampQueueItem(item: await _queueService.generateMediaItem(item), source: source)
            ..id = entry.playlistItemId;
        } else {
          _listenTogetherServiceLogger.warning("Skipping group track ${entry.itemId}, it could not be loaded");
        }
      }
    }
    return (items: items, playerCurrent: playerCurrent);
  }

  void _checkClock() {
    if (_clock.detectSuspend() && _clockNeeded) _runClock();
  }

  bool get _clockNeeded => switch (group.value?.timeline.state) {
    ListenTimelineState.starting || ListenTimelineState.playing => true,
    _ => false,
  };

  void _runClock() {
    _stopClock();
    _clockRunning = true;
    _clock.clearSamples();
    unawaited(_syncClock(_clockGeneration));
  }

  void _stopClock() {
    _clockGeneration++;
    _clockTimer?.cancel();
    _clockRunning = false;
  }

  Future<void> _syncClock(int generation) async {
    try {
      final sent = _clock.monotonicMicros;
      final time = await _jellyfinApiHelper.getUtcTime().timeout(_requestTimeout);
      _clock.addSample(
        sentMicros: sent,
        receivedMicros: _clock.monotonicMicros,
        serverReceivedMicros: time.requestReceptionTime.microsecondsSinceEpoch,
        serverSentMicros: time.responseTransmissionTime.microsecondsSinceEpoch,
      );
    } catch (error) {
      _listenTogetherServiceLogger.warning("Clock sync failed: $error");
    }
    if (generation != _clockGeneration) return;
    if (!_clockNeeded) {
      _clockRunning = false;
      return;
    }
    _clockTimer = Timer(
      _clock.sampleCount < _clockBurst ? _clockBurstInterval : _clockInterval,
      () => unawaited(_syncClock(generation)),
    );
  }

  Future<void> _follow(ListenGroup current) async {
    _checkClock();
    if (_clockNeeded && !_clockRunning) _runClock();
    final generation = ++_followGeneration;
    _startTimer?.cancel();
    final timeline = current.timeline;
    final output = current.members.firstWhereOrNull(isMe)?.output ?? true;
    if (!output) {
      _stopFollowing();
      _audioHandler.showGroupPlayback((
        playing: timeline.state == ListenTimelineState.playing,
        position: Duration(microseconds: timeline.positionMicrosAt(_serverMicros)),
      ));
      if (!_silent) {
        _silent = true;
        await _audioHandler.stopLocally();
      }
      await _moveTo(timeline, waitUntilReady: false);
      return;
    }
    if (_silent) {
      _silent = false;
      _preparedRevision = null;
      _audioHandler.showGroupPlayback(null);
    }
    switch (timeline.state) {
      case ListenTimelineState.stopped:
        _stopFollowing();
        await _audioHandler.pauseLocally();
      case ListenTimelineState.paused || ListenTimelineState.starting:
        _stopFollowing();
        if (!await _prepare(timeline, generation)) return;
        if (timeline.state == ListenTimelineState.starting) {
          unawaited(_command("Report", {"ReadyRevision": timeline.revision}));
        }
      case ListenTimelineState.playing:
        final startsInMicros = (timeline.anchorMicros ?? 0) - _serverMicros;
        if (startsInMicros <= 0) {
          _startFollowing(timeline.revision);
          return;
        }
        if (_preparedRevision != timeline.revision && !await _prepare(timeline, generation)) return;
        _startTimer = Timer(Duration(microseconds: max(0, (timeline.anchorMicros ?? 0) - _serverMicros)), () {
          if (generation != _followGeneration) return;
          unawaited(_audioHandler.playLocally());
          _startFollowing(timeline.revision);
        });
    }
  }

  Future<bool> _prepare(ListenTimeline timeline, int generation) async {
    await _audioHandler.pauseLocally();
    if (!await _moveTo(timeline, waitUntilReady: true) || generation != _followGeneration) return false;
    _preparedRevision = timeline.revision;
    return true;
  }

  Future<bool> _moveTo(ListenTimeline timeline, {required bool waitUntilReady}) async {
    final index = _localIndexOf(timeline.playlistItemId);
    if (index < 0) return false;
    if (index != _audioHandler.queueIndex ||
        (_audioHandler.playbackPosition.inMicroseconds - timeline.positionMicros).abs() > _positionToleranceMicros) {
      await _audioHandler.seekLocally(Duration(microseconds: timeline.positionMicros), index: index);
    }
    if (!waitUntilReady) return true;
    await _audioHandler.prepareLocally();
    await _audioHandler.playbackState
        .firstWhere((state) => state.processingState == AudioProcessingState.ready)
        .timeout(
          _readyTimeout,
          onTimeout: () {
            _listenTogetherServiceLogger.warning("Track did not load in time, reporting ready anyway");
            return _audioHandler.playbackState.value;
          },
        );
    return true;
  }

  int _localIndexOf(String? playlistItemId) => playlistItemId == null
      ? -1
      : _audioHandler.sequenceState.sequence.indexWhere(
          (source) => (source.tag as FinampQueueItem).id == playlistItemId,
        );

  void _startFollowing(int revision) {
    if (_followTimer != null && _followingRevision == revision) return;
    _stopFollowing();
    _followingRevision = revision;
    _errorSumMicros = 0;
    _errorSamples = 0;
    _followTimer = Timer.periodic(_followInterval, (_) => _followTick());
    _followTick();
  }

  void _stopFollowing() {
    _startTimer?.cancel();
    _followTimer?.cancel();
    _followTimer = null;
    _followingRevision = null;
    if (_corrector.speed != 1.0) {
      _corrector.reset();
      unawaited(_audioHandler.setSpeedLocally(1.0));
    }
  }

  void _followTick() {
    final current = group.value;
    if (current == null || _silent || _seeking || current.timeline.state != ListenTimelineState.playing) return;
    _checkClock();
    final timeline = current.timeline;
    final monotonic = _clock.monotonicMicros;
    final expected = timeline.positionMicrosAt(_clock.serverMicrosAt(monotonic)) + _outputDelayMicros;
    final localId = _queueService.getCurrentTrack()?.id;
    if (localId != timeline.playlistItemId) {
      if (!_isChangingTrack(current, localId, expected)) _seekIfAllowed(timeline, expected, monotonic);
      return;
    }
    if (_audioHandler.paused) {
      _seekIfAllowed(timeline, expected, monotonic);
      return;
    }
    if (_audioHandler.playbackState.value.processingState != AudioProcessingState.ready) return;
    final position = _audioHandler.playbackPosition.inMicroseconds;
    if (_isRepeatingTrack(current, position, expected)) return;
    final error = position - expected;
    if (_measureSeek) {
      _measureSeek = false;
      _corrector.learnSeek(error);
    }
    if (_corrector.needsSeek(error)) {
      _seekIfAllowed(timeline, expected, monotonic);
      return;
    }
    final speed = _corrector.speedFor(error);
    if (speed != null) unawaited(_audioHandler.setSpeedLocally(speed));
    _errorSumMicros += error.abs();
    if (++_errorSamples == _ticksPerReport) {
      unawaited(_command("Report", {"SyncErrorMs": _errorSumMicros ~/ _errorSamples ~/ 1000}));
      _errorSumMicros = 0;
      _errorSamples = 0;
    }
  }

  bool _isChangingTrack(ListenGroup current, String? localId, int expectedMicros) {
    final entries = current.queue.items;
    final index = current.currentIndex;
    if (index < 0 || localId == null) return false;
    final wraps = current.queue.repeatMode == FinampLoopMode.all;
    final next = index + 1 < entries.length ? index + 1 : (wraps ? 0 : -1);
    final previous = index > 0 ? index - 1 : (wraps ? entries.length - 1 : -1);
    if (next >= 0 && entries[next].playlistItemId == localId) {
      return entries[index].runTimeTicks ~/ 10 - expectedMicros < _trackChangeMicros;
    }
    return previous >= 0 && entries[previous].playlistItemId == localId && expectedMicros < _trackChangeMicros;
  }

  bool _isRepeatingTrack(ListenGroup current, int positionMicros, int expectedMicros) {
    if (current.queue.repeatMode != FinampLoopMode.one || current.currentIndex < 0) return false;
    final runTimeMicros = current.queue.items[current.currentIndex].runTimeTicks ~/ 10;
    return (positionMicros < _trackChangeMicros && runTimeMicros - expectedMicros < _trackChangeMicros) ||
        (expectedMicros < _trackChangeMicros && runTimeMicros - positionMicros < _trackChangeMicros);
  }

  void _seekIfAllowed(ListenTimeline timeline, int expectedMicros, int monotonicMicros) {
    if (monotonicMicros - _lastSeekMicros > _seekCooldownMicros) {
      unawaited(_seekTo(timeline, expectedMicros, monotonicMicros));
    }
  }

  Future<void> _seekTo(ListenTimeline timeline, int expectedMicros, int monotonicMicros) async {
    final index = _localIndexOf(timeline.playlistItemId);
    if (index < 0) return;
    bool stillFollowing() => _followTimer != null && _followingRevision == timeline.revision;
    _seeking = true;
    _lastSeekMicros = monotonicMicros;
    _corrector.reset();
    try {
      await _audioHandler.setSpeedLocally(1.0);
      await _audioHandler.prepareLocally();
      if (!stillFollowing()) return;
      final elapsed = _clock.monotonicMicros - monotonicMicros;
      await _audioHandler.seekLocally(
        Duration(microseconds: expectedMicros + elapsed + _corrector.seekLeadMicros),
        index: index,
      );
      if (!stillFollowing()) return;
      if (_audioHandler.paused) unawaited(_audioHandler.playLocally());
      _measureSeek = true;
    } finally {
      _seeking = false;
    }
  }

  Map<String, dynamic>? _seedBody({required bool play}) {
    final queue = _queueService.getQueue();
    if (queue.currentTrack == null) return null;
    return _queueBody(
      queue.fullQueue.map((item) => item.baseItemId),
      queue.previousTracks.length,
      _audioHandler.playbackPosition,
      shuffled: false,
      loopMode: _queueService.loopMode,
      play: play,
    );
  }

  Map<String, dynamic> _queueBody(
    Iterable<BaseItemId> itemIds,
    int index,
    Duration position, {
    required bool shuffled,
    required FinampLoopMode loopMode,
    required bool play,
  }) => {
    "ItemIds": itemIds.toList(),
    "StartIndex": index,
    "StartPositionTicks": position.inMicroseconds * 10,
    "Play": play,
    "RepeatMode": loopMode.name,
    "Shuffle": shuffled,
  };

  Future<void> _offerAvailableGroup() async {
    if (isActive || FinampSettingsHelper.finampSettings.isOffline || _userHelper.currentUser == null) return;
    try {
      for (final available in await _jellyfinApiHelper.getListenGroups()) {
        if (_offeredGroupIds.add(available.id)) {
          GlobalSnackbar.message(
            (context) => context.l10n.listenTogetherGroupAvailable(available.name),
            action: (context) => SnackBarAction(
              label: context.l10n.listenTogetherJoin,
              onPressed: () => unawaited(joinGroup(available.id)),
            ),
          );
          return;
        }
      }
    } catch (error) {
      _listenTogetherServiceLogger.warning("Could not list groups: $error");
    }
  }

  Future<bool> _step(String command) async {
    final playlistItemId = group.value?.timeline.playlistItemId;
    return playlistItemId != null && await _command(command, {"FromPlaylistItemId": playlistItemId});
  }

  Future<bool> _command(String command, [Map<String, dynamic> body = const {}]) async {
    final groupId = group.value?.id;
    if (groupId == null) return false;
    try {
      await _jellyfinApiHelper.listenGroupCommand(groupId, command, body).timeout(_requestTimeout);
      return true;
    } catch (error) {
      _listenTogetherServiceLogger.warning("$command failed: $error");
      return false;
    }
  }
}

import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/listen_together_service.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/offline_listen_helper.dart';
import 'package:finamp/services/playback_history_service.dart';
import 'package:finamp/services/playon_service.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_discord_rpc/flutter_discord_rpc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';
import 'package:just_audio/just_audio.dart';
import 'package:rxdart/rxdart.dart';

FinampQueueItem track(String name) {
  final item = BaseItemDto(id: BaseItemId(name), name: name, type: 'Audio');
  return FinampQueueItem(
    item: MediaItem(
      id: name,
      title: name,
      duration: const Duration(minutes: 3),
      extras: {'itemJson': item.toJson(), 'shouldTranscode': false},
    ),
    source: QueueItemSource.fromBaseItem(item),
  );
}

class FakeAudio extends Fake implements MusicPlayerBackgroundTask {
  @override
  final playbackState = BehaviorSubject<PlaybackState>.seeded(PlaybackState());
  List<FinampQueueItem> tracks = [];

  @override
  SequenceState get sequenceState => SequenceState(
    sequence: [for (final track in tracks) AudioSource.uri(Uri.parse('file:///${track.item.id}'), tag: track)],
    currentIndex: 0,
    shuffleIndices: const [],
    shuffleModeEnabled: false,
    loopMode: LoopMode.off,
  );
  @override
  bool get paused => !playbackState.value.playing;
  @override
  double get volume => 1;
  @override
  Duration get playbackPosition => playbackState.value.position;

  void emit({bool playing = true, int index = 0, Duration position = Duration.zero}) => playbackState.add(
    PlaybackState(
      playing: playing,
      processingState: AudioProcessingState.buffering,
      queueIndex: index,
      updatePosition: position,
    ),
  );
}

class FakeQueue extends Fake implements QueueService {
  final stream = BehaviorSubject<FinampQueueInfo?>.seeded(null);

  FinampQueueInfo info(FinampQueueItem? current) => FinampQueueInfo(
    id: 'queue',
    previousTracks: [],
    currentTrack: current,
    nextUp: [],
    queue: [],
    source: track('source').source,
    saveState: SavedQueueState.init,
    sourceLibrary: null,
  );
  @override
  BehaviorSubject<FinampQueueInfo?> getQueueStream() => stream;
  @override
  FinampQueueInfo getQueue() => info(null);
  @override
  List<FinampQueueItem> peekQueue({int? next, int previous = 0, bool current = false}) => [];
  @override
  FinampPlaybackOrder get playbackOrder => FinampPlaybackOrder.linear;
  @override
  FinampLoopMode get loopMode => FinampLoopMode.none;
}

class RecordingApi extends Fake implements JellyfinApiHelper {
  final reports = <String>[];
  @override
  Future<void> reportPlaybackStart(PlaybackProgressInfo info) async => reports.add('start ${info.itemId}');
  @override
  Future<void> updatePlaybackProgress(PlaybackProgressInfo info) async => reports.add('progress ${info.itemId}');
  @override
  Future<void> stopPlaybackProgress(PlaybackProgressInfo info) async => reports.add('stop ${info.itemId}');
}

class FakePlayOn extends Fake implements PlayOnService {
  @override
  bool isControlled = false;
}

class FakeOfflineListens extends Fake implements OfflineListenLogHelper {}

class FakeListenTogether extends Fake implements ListenTogetherService {
  @override
  bool isActive = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late FakeAudio audio;
  late FakeQueue queue;
  late RecordingApi api;
  late FakeListenTogether listenTogether;

  setUpAll(() => FlutterDiscordRPC.initialize('history-test').ignore());

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (call) async => null,
    );
    directory = await Directory.systemTemp.createTemp('finamp-history-test-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(28)) {
      Hive.registerAdapters();
      Hive.registerAdapter(ThemeModeAdapter());
      Hive.registerAdapter(ColorAdapter());
      Hive.registerAdapter(LocaleAdapter());
    }
    final box = await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    await box.put(
      'FinampSettings',
      FinampSettings(
        downloadLocations: [],
        downloadLocationsMap: {},
        tabSortBy: {},
        tabSortOrder: {},
        homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
        featureChipsConfiguration: const FinampFeatureChipsConfiguration(enabled: false, features: [], migrated: true),
        previousTracksPersistenceMode: PreviousTracksPersistenceMode.persistent,
        gridImageSize: 160,
        homeScreenImageSize: 160,
        deviceId: 'history-test',
      ),
    );
    audio = FakeAudio();
    queue = FakeQueue();
    api = RecordingApi();
    listenTogether = FakeListenTogether();
    GetIt.instance
      ..registerSingleton<MusicPlayerBackgroundTask>(audio)
      ..registerSingleton<QueueService>(queue)
      ..registerSingleton<JellyfinApiHelper>(api)
      ..registerSingleton<PlayOnService>(FakePlayOn())
      ..registerSingleton<ListenTogetherService>(listenTogether)
      ..registerSingleton<OfflineListenLogHelper>(FakeOfflineListens());
    PlaybackHistoryService();
    await pumpEventQueue();
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> play(List<FinampQueueItem> tracks, {int index = 0, Duration position = Duration.zero}) async {
    audio.tracks = tracks;
    queue.stream.add(queue.info(tracks[index]));
    audio.emit(index: index, position: position);
    await pumpEventQueue();
  }

  Future<void> clearQueue() async {
    audio.tracks = [];
    audio.emit();
    queue.stream.add(queue.info(null));
    await pumpEventQueue();
  }

  test('replacing a playing queue reports the first track of the new queue', () async {
    await play([track('old')]);
    audio.emit(position: const Duration(minutes: 1));
    await pumpEventQueue();
    await clearQueue();
    api.reports.clear();

    final album = [track('first'), track('second')];
    await play(album);
    expect(api.reports, ['start first']);

    audio.emit();
    await pumpEventQueue();
    expect(api.reports, ['start first']);

    await play(album, index: 1);
    expect(api.reports, ['start first', 'stop first', 'start second']);
  });

  test('replacing a playing queue from a later track reports that track once', () async {
    await play([track('old')]);
    await clearQueue();
    api.reports.clear();

    await play([track('first'), track('second')], index: 1);
    expect(api.reports.where((report) => report.startsWith('start')), ['start second']);
  });

  test('leaves reporting to the server while in a listening group', () async {
    listenTogether.isActive = true;
    await play([track('first'), track('second')]);
    audio.emit(position: const Duration(minutes: 1));
    await pumpEventQueue();
    await play([track('first'), track('second')], index: 1);
    await clearQueue();
    expect(api.reports, isEmpty);
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/sync_play_models.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/playon_service.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:finamp/services/sync_play_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';
import 'package:rxdart/rxdart.dart';

class FakeApi extends Fake implements JellyfinApiHelper {
  final groups = <SyncPlayGroup>[];
  final requests = <({String name, Map<String, dynamic> body, String? savedGroupId})>[];

  Iterable<Map<String, dynamic>> sent(String name) =>
      requests.where((request) => request.name == name).map((request) => request.body);

  @override
  Future<List<SyncPlayGroup>> getSyncPlayGroups() async => groups;

  @override
  Future<void> syncPlayRequest(String request, [Map<String, dynamic> body = const {}]) async =>
      requests.add((name: request, body: body, savedGroupId: FinampSettingsHelper.finampSettings.syncPlayGroupId));

  @override
  Future<SyncPlayUtcTime> getUtcTime() async {
    final now = DateTime.now().toUtc();
    return SyncPlayUtcTime(requestReceptionTime: now, responseTransmissionTime: now);
  }
}

class FakePlayOn extends Fake implements PlayOnService {
  @override
  final socketStates = BehaviorSubject.seeded(SocketState.disconnected);
  int refreshes = 0;

  @override
  SocketState get socketState => socketStates.value;

  @override
  Future<void> refreshListener() async => refreshes++;
}

class FakeQueue extends Fake implements QueueService {
  final _currentTrack = BehaviorSubject<FinampQueueItem?>.seeded(null);

  @override
  BehaviorSubject<FinampQueueItem?> getCurrentTrackStream() => _currentTrack;

  @override
  Future<void> get initialQueueLoaded async {}

  @override
  void restoreLocalModes() {}
}

class FakeAudio extends Fake implements MusicPlayerBackgroundTask {
  @override
  final playbackState = BehaviorSubject.seeded(PlaybackState());
}

class FakeUser extends Fake implements FinampUserHelper {
  @override
  final currentUser = FinampUser(
    id: 'user',
    publicAddress: 'http://localhost',
    localAddress: 'http://localhost',
    preferLocalNetwork: false,
    isLocal: false,
    accessToken: 'token',
    serverId: 'server',
  );
}

Map<String, dynamic> groupUpdate(String type, [Object? data]) => {'GroupId': 'g1', 'Type': type, 'Data': data};

final joined = groupUpdate('GroupJoined', {
  'GroupId': 'g1',
  'GroupName': "Ana's group",
  'State': 'Idle',
  'Participants': ['Ana'],
});

void main() {
  late Directory directory;
  late FakeApi api;
  late FakePlayOn playOn;

  Future<SyncPlayService> startService({String? savedGroupId}) async {
    await Hive.box<FinampSettings>('FinampSettings').put(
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
        deviceId: 'sync-play-test',
      )..syncPlayGroupId = savedGroupId,
    );
    final service = SyncPlayService();
    GetIt.instance.registerSingleton(service);
    service.initialize();
    await pumpEventQueue();
    return service;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('finamp-sync-play-test-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(28)) {
      Hive.registerAdapters();
      Hive.registerAdapter(ThemeModeAdapter());
      Hive.registerAdapter(ColorAdapter());
      Hive.registerAdapter(LocaleAdapter());
    }
    await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    api = FakeApi();
    playOn = FakePlayOn();
    GetIt.instance
      ..registerSingleton<JellyfinApiHelper>(api)
      ..registerSingleton<PlayOnService>(playOn)
      ..registerSingleton<QueueService>(FakeQueue())
      ..registerSingleton<MusicPlayerBackgroundTask>(FakeAudio())
      ..registerSingleton<FinampUserHelper>(FakeUser());
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('offers an available group and joins it from the prompt', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: GlobalSnackbar.rawMaterialAppScaffoldKey,
        navigatorKey: GlobalSnackbar.rawMaterialAppNavigatorKey,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(),
      ),
    );
    api.groups.add(SyncPlayGroup(groupId: 'g1', groupName: "Ana's group", participants: ['Ana']));
    await tester.runAsync(startService);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text("Ana's group is listening together"), findsOneWidget);
    await tester.tap(find.text('Join'));
    await tester.runAsync(pumpEventQueue);
    expect(FinampSettingsHelper.finampSettings.syncPlayGroupId, 'g1');
    expect(playOn.refreshes, 1);

    playOn.socketStates.add(SocketState.connected);
    await tester.runAsync(pumpEventQueue);
    expect(api.sent('Join').single, {'GroupId': 'g1'});
  });

  test('rejoins the saved group whenever the socket reconnects', () async {
    final service = await startService(savedGroupId: 'g1');
    playOn.socketStates.add(SocketState.connected);
    await pumpEventQueue();
    service.handleGroupUpdate(joined);
    await pumpEventQueue();
    expect(service.isActive, isTrue);

    playOn.socketStates.add(SocketState.disconnected);
    await pumpEventQueue();
    expect(service.isActive, isFalse, reason: 'controls stay local while the socket is down');
    expect(FinampSettingsHelper.finampSettings.syncPlayGroupId, 'g1');

    playOn.socketStates
      ..add(SocketState.connecting)
      ..add(SocketState.connected);
    await pumpEventQueue();
    service.handleGroupUpdate(joined);
    service.handleGroupUpdate(groupUpdate('NotInGroup'));
    await pumpEventQueue();

    expect(api.sent('Join'), List.filled(3, {'GroupId': 'g1'}));
  });

  test('leaves the group before forgetting it', () async {
    final service = await startService(savedGroupId: 'g1');
    playOn.socketStates.add(SocketState.connected);
    service.handleGroupUpdate(joined);
    await pumpEventQueue();

    await service.leaveGroup();

    expect(api.requests.lastWhere((request) => request.name == 'Leave').savedGroupId, 'g1');
    expect(FinampSettingsHelper.finampSettings.syncPlayGroupId, isNull);
    expect(service.isActive, isFalse);
  });

  test('forgets a saved group that ended while the app was closed', () async {
    final service = await startService(savedGroupId: 'g1');
    playOn.socketStates.add(SocketState.connected);
    await pumpEventQueue();
    service.handleGroupUpdate(groupUpdate('GroupDoesNotExist'));
    await pumpEventQueue();

    expect(FinampSettingsHelper.finampSettings.syncPlayGroupId, isNull);
    expect(service.wantsSocket, isFalse);
  });
}

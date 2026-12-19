import 'dart:convert';

import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/listen_together_models.dart';
import 'package:finamp/services/listen_together_sync.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group("ClockSync", () {
    test("uses the offset of the fastest round trip", () {
      final clock = ClockSync();
      clock.addSample(sentMicros: 0, receivedMicros: 400000, serverReceivedMicros: 5300000, serverSentMicros: 5300000);
      clock.addSample(
        sentMicros: 1000000,
        receivedMicros: 1020000,
        serverReceivedMicros: 6010000,
        serverSentMicros: 6010000,
      );
      clock.addSample(
        sentMicros: 2000000,
        receivedMicros: 2300000,
        serverReceivedMicros: 7000000,
        serverSentMicros: 7000000,
      );
      expect(clock.serverMicrosAt(10000000), 15000000);
    });

    test("forgets samples older than the window", () {
      final clock = ClockSync();
      clock.addSample(sentMicros: 0, receivedMicros: 0, serverReceivedMicros: 1000000, serverSentMicros: 1000000);
      for (var sample = 1; sample <= 6; sample++) {
        final sent = sample * 1000000;
        clock.addSample(
          sentMicros: sent,
          receivedMicros: sent + 10000,
          serverReceivedMicros: sent + 2005000,
          serverSentMicros: sent + 2005000,
        );
      }
      expect(clock.serverMicrosAt(0), 2000000);
    });

    group("after the phone sleeps", () {
      var monotonic = 0;
      var wall = 0;
      late ClockSync clock;

      setUp(() {
        monotonic = 0;
        wall = 1000000000;
        clock = ClockSync(monotonicMicros: () => monotonic, wallMicros: () => wall);
        clock.addSample(sentMicros: 0, receivedMicros: 0, serverReceivedMicros: 7000000, serverSentMicros: 7000000);
      });

      test("keeps the offset while both clocks agree", () {
        monotonic += 60000000;
        wall += 60100000;
        expect(clock.detectSuspend(), isFalse);
        expect(clock.serverMicrosAt(monotonic), 67000000);
        expect(clock.sampleCount, 1);
      });

      test("moves server time forward by the time the monotonic clock stood still", () {
        monotonic += 1000000;
        wall += 3601000000;
        expect(clock.detectSuspend(), isTrue);
        expect(clock.serverMicrosAt(monotonic), 3608000000);
        expect(clock.sampleCount, 0);
        expect(clock.detectSuspend(), isFalse);
      });

      test("a sample taken right after waking drops the samples from before", () {
        monotonic += 1000000;
        wall += 3601000000;
        clock.addSample(
          sentMicros: monotonic,
          receivedMicros: monotonic + 400000,
          serverReceivedMicros: 3608200000,
          serverSentMicros: 3608200000,
        );
        expect(clock.sampleCount, 1);
        expect(clock.serverMicrosAt(monotonic + 400000), 3608400000);
      });
    });
  });

  group("DriftCorrector", () {
    test("leaves small errors alone", () {
      final corrector = DriftCorrector();
      expect(corrector.speedFor(10000), isNull);
      expect(corrector.speed, 1.0);
    });

    test("slows down when ahead and settles back to normal speed", () {
      final corrector = DriftCorrector();
      expect(corrector.speedFor(40000), closeTo(0.99, 1e-9));
      expect(corrector.speedFor(36000), isNull);
      expect(corrector.speedFor(10000), closeTo(0.9975, 1e-9));
      expect(corrector.speedFor(3000), 1.0);
    });

    test("speeds up when behind, within the limit", () {
      final corrector = DriftCorrector();
      expect(corrector.speedFor(-900000), 1.0 + DriftCorrector.maxSpeedChange);
    });

    test("seeks only for large errors", () {
      final corrector = DriftCorrector();
      expect(corrector.needsSeek(900000), isFalse);
      expect(corrector.needsSeek(-1200000), isTrue);
    });

    test("learns how far ahead to seek", () {
      final corrector = DriftCorrector();
      corrector.learnSeek(-200000);
      expect(corrector.seekLeadMicros, 100000);
      corrector.learnSeek(400000);
      expect(corrector.seekLeadMicros, 0);
    });
  });

  test("parses server-sent events", () async {
    final events = await parseServerSentEvents(
      Stream.fromIterable([": heartbeat", "", "event: Snapshot", "data: {\"A\":1}", "", "data: one", "data: two", ""]),
    ).toList();
    expect(events, [(event: "Snapshot", data: "{\"A\":1}"), (event: "message", data: "one\ntwo")]);
  });

  group("ListenGroup", () {
    final snapshot = {
      "Id": "6f1c0c1e8b7a4c4f9d2e3a4b5c6d7e8f",
      "Name": "Group",
      "Version": 3,
      "Queue": {
        "Items": [
          {"PlaylistItemId": "a1", "ItemId": "b1", "RunTimeTicks": 1800000000},
        ],
        "RepeatMode": "All",
        "Shuffle": false,
      },
      "Timeline": {
        "State": "Playing",
        "PlaylistItemId": "a1",
        "PositionTicks": 50000000,
        "AnchorUtc": "2026-12-18T10:00:00.1234567Z",
        "Revision": 2,
      },
      "Members": [
        {
          "UserId": "u1",
          "UserName": "User",
          "DeviceId": "d1",
          "DeviceName": "Phone",
          "Output": true,
          "Connected": true,
          "SyncErrorMs": 12,
        },
      ],
    };

    test("reads a server snapshot", () {
      final group = ListenGroup.fromJson(jsonDecode(jsonEncode(snapshot)) as Map<String, dynamic>);
      expect(group.queue.repeatMode, FinampLoopMode.all);
      expect(group.queue.items.single.itemId.raw, "b1");
      expect(group.timeline.state, ListenTimelineState.playing);
      expect(group.timeline.anchorMicros, DateTime.utc(2026, 12, 18, 10, 0, 0, 123, 456).microsecondsSinceEpoch);
    });

    test("extrapolates the position only while playing after the anchor", () {
      final timeline = ListenGroup.fromJson(snapshot).timeline;
      final anchor = timeline.anchorMicros!;
      expect(timeline.positionMicrosAt(anchor - 1000000), 5000000);
      expect(timeline.positionMicrosAt(anchor + 2500000), 7500000);
    });

    test("applies partial updates", () {
      final group = ListenGroup.fromJson(snapshot);
      final updated = group.apply(
        ListenGroupUpdate.fromJson({
          "Version": 4,
          "Timeline": {"State": "Paused", "PlaylistItemId": "a1", "PositionTicks": 60000000, "Revision": 2},
        }),
      );
      expect(updated.version, 4);
      expect(updated.timeline.positionMicrosAt(1 << 60), 6000000);
      expect(identical(updated.queue, group.queue), isTrue);
      expect(identical(updated.members, group.members), isTrue);
    });
  });
}

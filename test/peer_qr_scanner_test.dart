import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/models/peer_link.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/widgets/peer_qr_scanner_screen.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class _MemoryDatabase extends FrontendDatabase {
  @override
  Future<Map<String, String>> readCache(String scope) async => {};
  @override
  Future<void> writeCache(String scope, Map<String, String> data) async {}
}

class _Service extends MessengerService {
  _Service() : super(frontendDatabase: _MemoryDatabase());
  String? self;
  @override
  String? get currentPeerKey => self;
}

class _Camera extends MobileScannerPlatform {
  final captures = StreamController<BarcodeCapture?>.broadcast();
  MobileScannerErrorCode? error;
  int starts = 0;
  int stops = 0;
  int disposals = 0;

  @override
  Stream<BarcodeCapture?> get barcodesStream => captures.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const ColoredBox(color: Colors.black);
  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    starts++;
    if (error != null) throw MobileScannerException(errorCode: error!);
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.unavailable,
      size: Size(640, 480),
      numberOfCameras: 1,
    );
  }

  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> dispose() async => disposals++;

  void scan(List<String> values) => captures.add(
    BarcodeCapture(
      barcodes: [
        for (final value in values)
          Barcode(rawValue: value, format: BarcodeFormat.qrCode),
      ],
    ),
  );
}

void main() {
  final link = PeerLink.fromPeerKey(
    'alice:${base64Encode(List.filled(32, 7))}',
  )!;
  late _Service service;
  late _Camera camera;

  Future<void> showHome(WidgetTester tester) async {
    final original = MobileScannerPlatform.instance;
    camera = _Camera();
    service = _Service();
    MobileScannerPlatform.instance = camera;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      MobileScannerPlatform.instance = original;
      await camera.captures.close();
      service.dispose();
    });
    await tester.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
    await tester.pumpAndSettle();
  }

  Future<void> openScanner(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Scan QR'));
    await tester.pumpAndSettle();
    expect(find.byType(PeerQrScannerScreen), findsOneWidget);
  }

  for (final self in [false, true]) {
    testWidgets(
      'scanned ${self ? 'own' : 'unknown'} link opens exactly one chat and releases camera',
      (tester) async {
        await showHome(tester);
        if (self) service.self = link.peerKey;
        await openScanner(tester);
        final capture = BarcodeCapture(
          barcodes: [Barcode(rawValue: link.url, format: BarcodeFormat.qrCode)],
        );
        // Repeated native detections in the same frame must not push two chats.
        final detect = tester
            .widget<MobileScanner>(find.byType(MobileScanner))
            .onDetect!;
        detect(capture);
        detect(capture);
        await tester.pumpAndSettle();
        expect(find.byType(PeerQrScannerScreen), findsNothing);
        expect(find.byType(ChatScreen, skipOffstage: false), findsOneWidget);
        expect(
          tester.widget<ChatScreen>(find.byType(ChatScreen)).peerId,
          self ? savedMessagesChatId : link.peerKey,
        );
        expect(camera.stops, greaterThan(0));
        expect(camera.disposals, 1);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(HomeScreen), findsOneWidget);
      },
    );
  }

  testWidgets(
    'rejects web links, relogin keys and broken peer links, then accepts a valid QR',
    (tester) async {
      await showHome(tester);
      await openScanner(tester);
      for (final value in [
        'https://example.com',
        'device:challenge.signature',
        'huginn://peer/alice',
      ]) {
        camera.scan([value]);
        await tester.pumpAndSettle();
        expect(find.byType(ChatScreen), findsNothing);
        expect(find.byType(PeerQrScannerScreen), findsOneWidget);
        expect(
          find.textContaining('This is not a Huginn peer link'),
          findsOneWidget,
        );
      }
      // A foreign code in the same frame must not hide a valid peer QR.
      camera.scan(['foreign QR', '  ${link.url}\n']);
      await tester.pumpAndSettle();
      expect(
        tester.widget<ChatScreen>(find.byType(ChatScreen)).peerId,
        link.peerKey,
      );
    },
  );

  testWidgets(
    'cancel preserves the search text and camera follows app lifecycle',
    (tester) async {
      await showHome(tester);
      await tester.enterText(find.byType(TextField), 'ali');
      await tester.pumpAndSettle();
      await openScanner(tester);
      expect(camera.starts, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(camera.stops, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(camera.starts, 2);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'ali',
      );
      expect(find.byType(ChatScreen), findsNothing);
      expect(camera.disposals, 1);
    },
  );

  for (final error in [
    MobileScannerErrorCode.permissionDenied,
    MobileScannerErrorCode.unsupported,
  ]) {
    testWidgets('reports camera $error and can be reopened', (tester) async {
      await showHome(tester);
      camera.error = error;
      await openScanner(tester);
      expect(
        find.textContaining(
          error == MobileScannerErrorCode.permissionDenied
              ? 'Camera access is denied'
              : 'No camera is available',
        ),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      camera.error = null;
      await openScanner(tester);
      camera.scan([link.url]);
      await tester.pumpAndSettle();
      expect(
        tester.widget<ChatScreen>(find.byType(ChatScreen)).peerId,
        link.peerKey,
      );
    });
  }

  testWidgets('unsupported desktop never starts a camera', (tester) async {
    await showHome(tester);
    await openScanner(tester);
    expect(
      find.textContaining(
        'Camera scanning is available on Android, iOS and macOS',
      ),
      findsOneWidget,
    );
    expect(camera.starts, 0);
    expect(find.byType(MobileScanner), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('group invitations have no scan button', (tester) async {
    await showHome(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(
          service: service,
          peerId: 'group',
          peerName: 'Group',
          isGroup: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Invite to group'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byTooltip('Scan QR'), findsNothing);
    expect(find.byIcon(Icons.qr_code_scanner), findsNothing);
  });
}

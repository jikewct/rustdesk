import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/network_quality_menu.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart' as models;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  bool show = false;

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';
  @override
  bool isDisableAb({dynamic hint}) => false;
  @override
  bool isDisableAccount({dynamic hint}) => false;
  @override
  bool isDisableGroupPanel({dynamic hint}) => false;
  @override
  Future<bool?> sessionGetToggleOption(
          {required SessionID sessionId,
          required String arg,
          dynamic hint}) async =>
      show;
  @override
  Future<void> sessionToggleOption(
      {required SessionID sessionId,
      required String value,
      dynamic hint}) async {
    expect(value, 'show-quality-monitor');
    show = !show;
  }
}

void main() {
  final binding = _Binding();
  setUpAll(() async {
    isTest = true;
    platformFFI.setBindingForTesting(binding);
    await initGlobalFFI();
  });

  int remoteClicks = 0;
  Future<void> mount(
      WidgetTester tester, AxisDirection direction, Alignment alignment) async {
    remoteClicks = 0;
    gFFI.ffiModel.pi.displays
      ..clear()
      ..add(models.Display()
        ..width = 1920
        ..height = 1080);
    gFFI.ffiModel.setConnectionType('peer', true, true, 'WebRTC');
    gFFI.qualityMonitorModel.updateQualityStatus(
        {'delay': '10', 'fps': '{"0":0}', 'codec_format': 'H265'});
    final controller = OverlayPortalController();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Stack(children: [
        Positioned.fill(
            child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => remoteClicks++)),
        Align(
            alignment: alignment,
            child: NetworkQualityMenu(
              ffi: gFFI,
              controller: controller,
              direction: direction,
              onDismiss: () {},
            )),
      ])),
    ));
    await tester.pump();
  }

  testWidgets('live latency and route, idle FPS and outside click isolation',
      (tester) async {
    await mount(tester, AxisDirection.down, Alignment.topLeft);
    expect(find.text('10ms'), findsOneWidget);
    await tester.tap(find.text('P2P'));
    await tester.pumpAndSettle();
    expect(find.text('H265'), findsOneWidget);
    expect(find.text('10ms'), findsNWidgets(2));
    expect(find.text('1920 × 1080'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.textContaining('Direct and encrypted'), findsOneWidget);
    gFFI.ffiModel.setConnectionType('peer', true, false, 'WebRTC');
    gFFI.qualityMonitorModel.updateQualityStatus({'delay': '231'});
    await tester.pump();
    expect(find.text('RELAY'), findsOneWidget);
    expect(find.textContaining('WebRTC · TURN'), findsOneWidget);
    expect(find.text('231ms'), findsNWidgets(2));
    expect(find.textContaining('Relayed and encrypted'), findsOneWidget);
    await tester.tapAt(const Offset(650, 400));
    await tester.pumpAndSettle();
    expect(find.text('H265'), findsNothing);
    expect(remoteClicks, 0);
  });

  testWidgets('connection details show IPs by default and refresh on reconnect',
      (tester) async {
    await mount(tester, AxisDirection.down, Alignment.topLeft);
    final event = gFFI.ffiModel.startEventListener(gFFI.sessionId, 'peer');
    await event({
      'name': 'connection_ready',
      'secure': 'true',
      'direct': 'true',
      'stream_type': 'UDP',
      'details': {
        'local_ip': '192.168.1.10',
        'local_port': 50001,
        'remote_ip': '198.51.100.20',
        'remote_port': 40002,
        'local_nat': 'Asymmetric',
        'remote_nat': 'Symmetric',
      },
    });
    await tester.tap(find.text('P2P'));
    await tester.pumpAndSettle();
    expect(find.textContaining('UDP / KCP'), findsOneWidget);
    expect(find.text('IP / NAT'), findsNothing);
    expect(find.byIcon(Icons.visibility), findsNothing);
    expect(find.text('50001'), findsOneWidget);
    expect(find.text('40002'), findsOneWidget);
    expect(find.text('Asymmetric'), findsOneWidget);
    expect(find.text('192.168.1.10'), findsOneWidget);
    expect(find.text('198.51.100.20'), findsOneWidget);
    String? copied;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    await tester.tap(find.text('198.51.100.20'));
    expect(copied, '198.51.100.20');
    await event({
      'name': 'connection_ready',
      'secure': 'true',
      'direct': 'false',
      'stream_type': 'Relay',
      'details': {
        'network': 'IPv6',
        'remote_ip': '2001:db8::1',
        'remote_port': 21117,
      },
    });
    await tester.pumpAndSettle();
    expect(find.text('Relay Server'), findsOneWidget);
    expect(find.text('IPv6'), findsOneWidget);
    expect(find.text('2001:db8::1'), findsOneWidget);
    expect(find.text('198.51.100.20'), findsNothing);
    expect(find.text('Asymmetric'), findsNothing);
  });

  testWidgets('pin persists via monitor option and allows remote input',
      (tester) async {
    await mount(tester, AxisDirection.up, Alignment.bottomRight);
    await tester.tap(find.text('P2P'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.push_pin_outlined));
    await tester.pumpAndSettle();
    expect(binding.show, isTrue);
    await tester.tapAt(const Offset(25, 100));
    await tester.pumpAndSettle();
    expect(remoteClicks, 1);
    expect(find.text('H265'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(binding.show, isFalse);
    expect(find.text('H265'), findsNothing);
  });

  testWidgets('stored preference and display menu update the panel',
      (tester) async {
    binding.show = true;
    await gFFI.qualityMonitorModel.checkShowQualityMonitor(gFFI.sessionId);
    await mount(tester, AxisDirection.down, Alignment.topRight);
    expect(find.text('H265'), findsOneWidget);
    binding.show = false;
    await gFFI.qualityMonitorModel.checkShowQualityMonitor(gFFI.sessionId);
    await tester.pumpAndSettle();
    expect(find.text('H265'), findsNothing);
    expect(find.text('P2P'), findsOneWidget);
  });

  for (final left in [true, false]) {
    testWidgets('vertical toolbar opens inward (left: $left)', (tester) async {
      await mount(tester, left ? AxisDirection.right : AxisDirection.left,
          left ? Alignment.bottomLeft : Alignment.bottomRight);
      await tester.tap(find.text('P2P'));
      await tester.pumpAndSettle();
      expect(find.text('H265'), findsOneWidget);
      expect(tester.getRect(find.text('H265')).bottom, lessThan(600));
      expect(tester.takeException(), isNull);
    });
  }
}

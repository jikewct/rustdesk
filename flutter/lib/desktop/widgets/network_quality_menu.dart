import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';

/// The session's existing "Show quality monitor" option pins the popup.
/// Transient clicks never change the preference or start a second sampler.
class NetworkQualityMenu extends StatefulWidget {
  const NetworkQualityMenu({
    super.key,
    required this.ffi,
    required this.controller,
    required this.direction,
    required this.onDismiss,
  });

  final FFI ffi;
  final OverlayPortalController controller;
  final AxisDirection direction;
  final VoidCallback onDismiss;

  @override
  State<NetworkQualityMenu> createState() => _NetworkQualityMenuState();
}

class _NetworkQualityMenuState extends State<NetworkQualityMenu> {
  QualityMonitorModel get quality => widget.ffi.qualityMonitorModel;
  late bool pinned;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    pinned = quality.show;
    quality.addListener(_syncPin);
    if (pinned) widget.controller.show();
  }

  @override
  void dispose() {
    quality.removeListener(_syncPin);
    super.dispose();
  }

  void _syncPin() {
    if (quality.show == pinned) return;
    setState(() => pinned = quality.show);
    if (pinned) {
      widget.controller.show();
    } else {
      _dismiss();
    }
  }

  void _dismiss() {
    widget.controller.hide();
    widget.onDismiss();
  }

  Future<void> _togglePin() async {
    if (saving) return;
    saving = true;
    final id = widget.ffi.sessionId;
    try {
      await bind.sessionToggleOption(
          sessionId: id, value: 'show-quality-monitor');
      if (mounted) await quality.checkShowQualityMonitor(id);
    } finally {
      saving = false;
    }
  }

  void _toggle() {
    if (!widget.controller.isShowing) {
      widget.controller.show();
    } else if (pinned) {
      _togglePin();
    } else {
      _dismiss();
    }
  }

  Widget _live(Widget Function(_Stats) builder) => ListenableBuilder(
        listenable: Listenable.merge([quality, widget.ffi.ffiModel]),
        builder: (_, __) => builder(_Stats(widget.ffi)),
      );

  @override
  Widget build(BuildContext context) {
    final vertical = axisDirectionToAxis(widget.direction) == Axis.horizontal;
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: widget.controller,
      overlayChildBuilder: _overlay,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: InkWell(
          onTap: _toggle,
          borderRadius: BorderRadius.circular(7),
          child: SizedBox(
            width: vertical ? 36 : 106,
            height: vertical ? 64 : 32,
            child: _live((stats) => _indicator(stats, vertical)),
          ),
        ),
      ),
    );
  }

  Widget _indicator(_Stats stats, bool vertical) {
    final color = stats.color(Theme.of(context).brightness == Brightness.dark);
    return Semantics(
      button: true,
      label: translate('Network'),
      child: Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.signal_cellular_alt_rounded, size: 18, color: color),
          const SizedBox(width: 3, height: 2),
          Flexible(
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(stats.delay,
                      style: TextStyle(
                          color: color,
                          fontSize: 13,
                          fontWeight: FontWeight.w700)))),
          const SizedBox(width: 5, height: 2),
          Text(stats.route,
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _overlay(BuildContext context, OverlayChildLayoutInfo info) {
    final rect = MatrixUtils.transformRect(
        info.childPaintTransform, Offset.zero & info.childSize);
    final size = info.overlaySize;
    const gap = 8.0;
    final side = widget.direction;
    final width = math.min(288.0, math.max(0.0, size.width - 2 * gap));
    final left = switch (side) {
      AxisDirection.right => rect.right + gap,
      AxisDirection.left => rect.left - width - gap,
      _ => rect.left,
    };
    // For side docking align the panel with the badge, opening toward
    // whichever end of the window has more room.
    final sideways = axisDirectionToAxis(side) == Axis.horizontal;
    final above = side == AxisDirection.up ||
        (sideways && rect.center.dy > size.height / 2);
    final inset = sideways
        ? math.max(gap, above ? size.height - rect.bottom : rect.top)
        : (above ? size.height - rect.top : rect.bottom) + gap;
    return Stack(children: [
      // Consume the dismissing click before it reaches the remote machine.
      if (!pinned)
        Positioned.fill(
            child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _dismiss(),
        )),
      Positioned(
        left:
            left.clamp(gap, math.max(gap, size.width - width - gap)).toDouble(),
        top: above ? null : inset,
        bottom: above ? inset : null,
        width: width,
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: math.max(0, size.height - inset - gap)),
          child: Material(
            color: const Color(0xF51C2230),
            elevation: 8,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
              child: _live(_details),
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _headerButton({
    required String tooltip,
    required VoidCallback onPressed,
    required IconData icon,
    bool selected = false,
  }) =>
      IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        isSelected: selected,
        icon: Icon(icon),
        iconSize: 18,
        color: selected ? Colors.lightBlueAccent : Colors.white70,
        splashRadius: 14,
        hoverColor: Colors.white12,
        focusColor: Colors.white12,
        highlightColor: Colors.white24,
        splashColor: Colors.white24,
      );

  Widget _details(_Stats stats) {
    final data = quality.data;
    return DefaultTextStyle(
      style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.35),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(Icons.signal_cellular_alt_rounded,
              color: stats.color(true), size: 19),
          const SizedBox(width: 7),
          Expanded(
              child: Text(translate('Network'),
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15))),
          _headerButton(
            tooltip: translate('Show quality monitor'),
            onPressed: _togglePin,
            selected: pinned,
            icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
          ),
          _headerButton(
            tooltip: translate('Close'),
            onPressed: _toggle,
            icon: Icons.close,
          ),
        ]),
        _row('Connection', stats.connection),
        if (stats.model.cachedPeerData.connectionDetails case final details?)
          ..._endpoints(details, stats.model.direct == true),
        _row('Delay', stats.delay, stats.color(true)),
        _row('Speed', data.speed),
        _row('FPS', data.fps),
        const Divider(color: Colors.white24, height: 20),
        _row('Resolution', stats.resolution),
        _row('Bitrate',
            data.targetBitrate == null ? null : '${data.targetBitrate} kb/s'),
        _row('Codec', data.codecFormat),
        _row('Chroma', data.chroma),
      ]),
    );
  }

  List<Widget> _endpoints(Map<String, dynamic> data, bool direct) {
    Widget address(String label, String? ip) {
      if (ip == null) return _row(label, null);
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Clipboard.setData(ClipboardData(text: ip)),
          child: _row(label, ip),
        ),
      );
    }

    return [
      _row('Network', data['network']),
      address('${translate('Local')} IP', data['local_ip']),
      _row('Local Port', data['local_port']?.toString()),
      address(direct ? '${translate('Remote')} IP' : 'Relay Server',
          data['remote_ip']),
      _row(direct ? 'Remote Port' : 'Port', data['remote_port']?.toString()),
      _row('${translate('Local')} NAT', data['local_nat']),
      _row('${translate('Remote')} NAT', data['remote_nat']),
      const Divider(color: Colors.white24),
    ];
  }

  Widget _row(String label, String? value, [Color? color]) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
              flex: 2,
              child: Text(translate(label),
                  style: const TextStyle(color: Color(0xFFB5C1D3)))),
          const SizedBox(width: 8),
          Expanded(
              flex: 3,
              child: Text(value ?? '—',
                  textAlign: TextAlign.end,
                  style: TextStyle(
                      color: color ?? Colors.white,
                      fontWeight: FontWeight.w500))),
        ]),
      );
}

class _Stats {
  _Stats(FFI ffi)
      : model = ffi.ffiModel,
        ms = int.tryParse(ffi.qualityMonitorModel.data.delay ?? '');

  final FfiModel model;
  final int? ms;

  String get delay => ms == null ? '—' : '${ms}ms';
  String get route => switch (model.direct) {
        true => 'P2P',
        false => 'RELAY',
        null => '—',
      };

  String get connection {
    final direct = model.direct;
    final secure = model.secure;
    if (direct == null || secure == null) return '—';
    final stream = model.cachedPeerData.streamType;
    final transport = switch (stream) {
      'UDP' || 'IPv6' => 'UDP / KCP',
      _ when model.cachedPeerData.connectionDetails?['websocket'] == true =>
        'WebSocket',
      _ when !direct && stream.startsWith('WebRTC') => '$stream · TURN',
      _ => stream,
    };
    return getConnectionText(secure, direct, transport);
  }

  String? get resolution {
    final pi = model.pi;
    final i = pi.currentDisplay;
    if (i < 0 || i >= pi.displays.length) return null;
    final d = pi.displays[i];
    return '${d.width} × ${d.height}';
  }

  Color color(bool dark) => switch (ms) {
        null => dark ? Colors.white54 : Colors.black45,
        < 50 => dark ? const Color(0xFF53E5A1) : const Color(0xFF087A49),
        < 100 => dark ? Colors.amberAccent : const Color(0xFF916300),
        < 200 => dark ? Colors.orangeAccent : const Color(0xFFBC5000),
        _ => dark ? Colors.redAccent.shade100 : const Color(0xFFC12B33),
      };
}

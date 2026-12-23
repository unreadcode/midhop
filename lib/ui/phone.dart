import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/models.dart';
import '../engine/qr.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'address_menu.dart';
import 'choice.dart';
import 'copy_button.dart';
import 'palette.dart';
import 'sheet.dart';
import 'windows.dart';

/// Leads a phone or tablet through its proxy and the certificate.
Future<void> showPhone(BuildContext context, EngineSession session) => showSheet<void>(
  context,
  kind: 'phone',
  builder: (_) => _Phone(session: session),
);

/// For apps whose developer sits here.
const _androidConfig = '''
<!-- res/xml/network_security_config.xml
     In AndroidManifest.xml: <application android:networkSecurityConfig="@xml/network_security_config"> -->
<network-security-config>
    <debug-overrides>
        <trust-anchors>
            <certificates src="user" />
        </trust-anchors>
    </debug-overrides>
</network-security-config>
''';

class _Phone extends StatefulWidget {
  const _Phone({required this.session});

  final EngineSession session;

  @override
  State<_Phone> createState() => _PhoneState();
}

class _PhoneState extends State<_Phone> {
  List<(String, String)> _addresses = const [];
  List<Device> _devices = const [];
  String _ip = '', _error = '';
  bool _android = false, _busy = false;
  late final Timer _timer;

  String get _shared => widget.session.status?.shared ?? '';

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_changed);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_look()));
    unawaited(_look());
  }

  @override
  void dispose() {
    _timer.cancel();
    widget.session.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  /// Sees which networks there are, or how far the devices are.
  Future<void> _look() async {
    if (_busy) return;
    _busy = true;
    try {
      if (_shared.isEmpty) {
        final found = await ownAddresses();
        if (mounted) setState(() => _addresses = _likelyFirst(found));
      } else if (widget.session.client case final client?) {
        final devices = await client.devices();
        if (mounted) setState(() => _follow(devices));
      }
    } on EngineError catch (e) {
      debugPrint('phone: $e');
    } on IOException catch (e) {
      debugPrint('phone: $e'); // the session reports a lost engine
    } finally {
      _busy = false;
    }
  }

  /// Home and office networks before those of tunnels and virtual machines.
  static List<(String, String)> _likelyFirst(List<(String, String)> all) {
    final inner = RegExp(r'^(utun|tun|tap|bridge|vmnet|vmenet|docker|veth|virbr|vEthernet)', caseSensitive: false);
    return [...all.where((a) => !inner.hasMatch(a.$2)), ...all.where((a) => inner.hasMatch(a.$2))];
  }

  /// A device that has just come in is the one being set up.
  void _follow(List<Device> devices) {
    final known = {for (final d in _devices) d.ip};
    final fresh = devices.where((d) => !known.contains(d.ip)).firstOrNull;
    final before = _device?.name ?? '';
    _devices = devices;
    if (fresh != null) _ip = fresh.ip;
    final d = _device, name = d?.name ?? '';
    if (name.isNotEmpty && (fresh != null || name != before)) _android = name == 'Android';
  }

  Device? get _device => _devices.where((d) => d.ip == _ip).firstOrNull ?? _devices.firstOrNull;

  Future<void> _share(String ip) async {
    setState(() => _error = '');
    try {
      await widget.session.share(ip);
      if (mounted) setState(() => _devices = const []);
      unawaited(_look());
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on IOException {
      // The session reports a lost engine.
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), on = _shared.isNotEmpty;
    return Sheet(
      title: t.phone,
      width: 680,
      height: 520,
      error: _error,
      leading: on ? OutlinedButton(onPressed: () => unawaited(_share('')), child: Text(t.stopSharing)) : null,
      actions: [if (on) FilledButton(onPressed: () => closeSheet(context), child: Text(t.done))],
      child: on ? _steps(t) : _networks(t),
    );
  }

  Widget _networks(AppLocalizations t) {
    final p = Palette.of(context);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(t.phoneNetwork, style: Type.title),
        const SizedBox(height: 4),
        Text(t.phoneNetworkHelp, style: Type.small.copyWith(color: p.faint)),
        const SizedBox(height: 14),
        if (_addresses.isEmpty) Text(t.noNetwork, style: TextStyle(color: p.faint)),
        for (final (ip, name) in _addresses)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: p.raised,
              borderRadius: Sizes.radius,
              child: InkWell(
                onTap: () => unawaited(_share(ip)),
                hoverColor: p.hover,
                borderRadius: Sizes.radius,
                mouseCursor: SystemMouseCursors.basic,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    children: [
                      Expanded(child: Text(ip, style: Type.figures)),
                      Text(name, style: Type.small.copyWith(color: p.faint)),
                      const SizedBox(width: 8),
                      Icon(CupertinoIcons.chevron_right, size: 11, color: p.faint),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _steps(AppLocalizations t) {
    final p = Palette.of(context), d = _device, page = 'http://$_shared/';
    final colon = _shared.lastIndexOf(':');
    final host = _shared.substring(0, colon), port = _shared.substring(colon + 1);
    final small = Type.small.copyWith(color: p.faint);
    final https = d?.https ?? false, proxied = d?.proxied ?? false;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 212,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: p.line)),
          ),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  label: t.phoneCode(page),
                  image: true,
                  child: ClipRRect(
                    borderRadius: Sizes.radius,
                    child: SizedBox.square(dimension: 172, child: CustomPaint(painter: _Code(page))),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: SelectableText(page, style: small)),
                    CopyButton(() => page),
                  ],
                ),
                const SizedBox(height: 8),
                Text(t.phoneUnreachable, style: small),
              ],
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    for (final (android, name) in const [(false, 'iPhone / iPad'), (true, 'Android')])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(name),
                          showCheckmark: false,
                          selected: _android == android,
                          onSelected: (_) => setState(() => _android = android),
                        ),
                      ),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _devices.length > 1
                            ? Choice(
                                tooltip: t.phoneDevice,
                                value: d!.ip,
                                options: [for (final d in _devices) (d.ip, '${d.name} ${d.ip}'.trim())],
                                onChoose: (ip) => setState(() => _ip = ip),
                              )
                            : Text(
                                '${d?.name ?? ''} ${d?.ip ?? ''}'.trim(),
                                overflow: TextOverflow.ellipsis,
                                style: small,
                              ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _Step(
                  1,
                  t.phoneScan,
                  done: d != null,
                  children: [Text(t.phoneScanHelp, style: small)],
                ),
                _Step(
                  2,
                  t.phoneProxy,
                  done: proxied,
                  children: [
                    Text(_android ? t.phoneProxyAndroid : t.phoneProxyApple, style: small),
                    const SizedBox(height: 6),
                    SelectableText.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: '${t.phoneServer}  ', style: small),
                          TextSpan(text: host, style: Type.strong),
                          TextSpan(text: '      ${t.phonePort}  ', style: small),
                          TextSpan(text: port, style: Type.strong),
                        ],
                      ),
                      style: Type.figures,
                    ),
                  ],
                ),
                _Step(
                  3,
                  t.phoneCert,
                  done: https,
                  children: [
                    Text(_android ? t.phoneCertAndroid : t.phoneCertApple, style: small),
                    if (_android)
                      Row(
                        children: [
                          Expanded(child: Text(t.phoneAppsAndroid, style: small)),
                          CopyButton(() => _androidConfig, tooltip: t.copyAndroidConfig),
                        ],
                      ),
                  ],
                ),
                _Step(
                  4,
                  t.phoneTry,
                  done: https,
                  children: [
                    if (https)
                      Text(t.phoneReady, style: Type.small.copyWith(color: p.success))
                    else if (d != null && d.refused.isNotEmpty)
                      Text(t.phoneRefused(d.refused), style: Type.small.copyWith(color: p.warning))
                    else
                      Text(t.phoneTryHelp, style: small),
                  ],
                ),
                Text(t.phoneAfter, style: small),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A numbered step that gets a tick.
class _Step extends StatelessWidget {
  const _Step(this.number, this.title, {required this.done, required this.children});

  final int number;
  final String title;
  final bool done;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 28,
            height: 20,
            child: Align(
              alignment: Alignment.centerLeft,
              child: done
                  ? Icon(
                      CupertinoIcons.checkmark_circle_fill,
                      size: 18,
                      color: p.success,
                      semanticLabel: AppLocalizations.of(context).done,
                    )
                  : Text('$number', style: Type.title.copyWith(color: p.faint)),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Type.strong),
                const SizedBox(height: 2),
                ...children,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Dark on white in either theme, since not every camera reads the reverse.
class _Code extends CustomPainter {
  _Code(this.text) : _dark = qrCode(text);

  final String text;
  final List<List<bool>> _dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xffffffff));
    const margin = 4;
    final step = size.width / (_dark.length + 2 * margin);
    final path = Path();
    for (final (y, row) in _dark.indexed) {
      for (final (x, on) in row.indexed) {
        if (on) path.addRect(Rect.fromLTWH((x + margin) * step, (y + margin) * step, step, step));
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xff000000)
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(_Code old) => old.text != text;
}

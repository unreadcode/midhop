import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show compute, listEquals;
import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/models.dart';
import '../engine/prefs.dart';
import '../engine/proto_schema.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'copy_button.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';
import 'window.dart';
import 'windows.dart';

enum SettingsPart { protos, certificate }

/// Opens at the part [at] if it is given. With [clientCertFor], it opens
/// at a new client certificate for that host.
Future<void> showSettings(
  BuildContext context,
  EngineSession session, {
  SettingsPart? at,
  String clientCertFor = '',
}) async {
  final client = session.client;
  if (client == null) return;
  try {
    final (settings, certificate) = await (client.settings(), client.certificate()).wait;
    if (!context.mounted) return;
    _SettingsSheetState._shown?._goTo(at, clientCertFor);
    await showSheet<void>(
      context,
      kind: 'settings',
      dismissible: false,
      builder: (_) => SettingsSheet(
        session: session,
        settings: settings,
        certificate: certificate,
        at: at,
        clientCertFor: clientCertFor,
      ),
    );
    unawaited(session.loadCertificate());
  } on ParallelWaitError {
    // The session reports a lost engine.
  }
}

/// Tells settings that are being edited what was changed elsewhere, so that
/// saving them does not undo it.
void passthroughAdded(String host) => _SettingsSheetState._shown?._addHost(host);

class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.session,
    required this.settings,
    required this.certificate,
    this.at,
    this.clientCertFor = '',
  });

  final EngineSession session;
  final Settings settings;
  final Certificate certificate;
  final SettingsPart? at;
  final String clientCertFor;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

/// The fields of a [ClientCert].
class _CertFields {
  _CertFields(ClientCert c)
    : host = TextEditingController(text: c.host),
      cert = TextEditingController(text: c.cert),
      key = TextEditingController(text: c.key);

  final TextEditingController host, cert, key;

  ClientCert get value => ClientCert(host: host.text.trim(), cert: cert.text.trim(), key: key.text.trim());

  void dispose() {
    host.dispose();
    cert.dispose();
    key.dispose();
  }
}

/// The fields of a [Reverse].
class _ReverseFields {
  _ReverseFields(this.saved)
    : port = TextEditingController(text: '${saved.port}'),
      to = TextEditingController(text: saved.to);

  final Reverse saved;
  final TextEditingController port, to;

  Reverse get value => Reverse(port: int.tryParse(port.text.trim()) ?? 0, to: to.text.trim());

  /// Known only for what is in use, not for what is being typed.
  String get problem => value.port == saved.port && value.to == saved.to ? saved.problem : '';

  void dispose() {
    port.dispose();
    to.dispose();
  }
}

class _SettingsSheetState extends State<SettingsSheet> {
  late String _kind = switch (widget.settings.upstream) {
    'auto' || 'direct' => widget.settings.upstream,
    _ => 'custom',
  };
  late final _address = TextEditingController(text: _kind == 'custom' ? widget.settings.upstream : '');
  late final _hosts = TextEditingController(text: widget.settings.passthrough.join('\n'));
  late final _certs = [for (final c in widget.settings.clientCerts) _CertFields(c)];
  late final _reverse = [for (final r in widget.settings.reverse) _ReverseFields(r)];
  final _removed = <_CertFields>[]; // still shown until the next frame
  final _removedReverse = <_ReverseFields>[];
  final _newCert = GlobalKey(), _protosPart = GlobalKey();
  late final _protos = TextEditingController(text: widget.session.protos.paths.join('\n'));
  late ProtoSchema _schema = widget.session.protos.schema;
  late bool _keep = widget.settings.keepSession;
  Timer? _checking;
  late Certificate _certificate = widget.certificate;
  bool _busy = false;
  String _error = '';
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _shown = this;
    widget.session.addListener(_follow);
    if (_protos.text.isNotEmpty) _checkProtos(); // they may have changed since
    _goTo(widget.at, widget.clientCertFor);
  }

  /// The one on screen. There is at most one.
  static _SettingsSheetState? _shown;

  /// The certificate can be trusted from the main window, too.
  void _follow() {
    final now = widget.session.certificate;
    if (now != null && !_busy && now.trusted != _certificate.trusted) setState(() => _certificate = now);
  }

  void _addHost(String host) {
    final lines = const LineSplitter().convert(_hosts.text);
    if (!lines.contains(host)) _hosts.text = [...lines, host].join('\n');
  }

  void _goTo(SettingsPart? at, String clientCertFor) {
    if (clientCertFor.isNotEmpty) {
      setState(() => _certs.add(_CertFields(ClientCert(host: clientCertFor))));
      WidgetsBinding.instance.addPostFrameCallback((_) => _showNew());
    }
    switch (at) {
      case SettingsPart.certificate: // the last part
        WidgetsBinding.instance.addPostFrameCallback((_) => _scroll.jumpTo(_scroll.position.maxScrollExtent));
      case SettingsPart.protos:
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_protosPart.currentContext case final context?) unawaited(Scrollable.ensureVisible(context));
        });
      case null:
    }
  }

  @override
  void dispose() {
    if (_shown == this) _shown = null;
    widget.session.removeListener(_follow);
    _scroll.dispose();
    _address.dispose();
    _hosts.dispose();
    _protos.dispose();
    _checking?.cancel();
    for (final c in [..._certs, ..._removed]) {
      c.dispose();
    }
    for (final r in [..._reverse, ..._removedReverse]) {
      r.dispose();
    }
    super.dispose();
  }

  void _showNew() {
    if (_newCert.currentContext case final context?) unawaited(Scrollable.ensureVisible(context, alignment: .5));
  }

  void _addCert() {
    setState(() => _certs.add(_CertFields(ClientCert())));
    WidgetsBinding.instance.addPostFrameCallback((_) => _showNew());
  }

  void _addReverse() {
    final used = {for (final r in _reverse) r.value.port};
    var port = 9001;
    while (used.contains(port)) {
      port++;
    }
    setState(() => _reverse.add(_ReverseFields(Reverse(port: port))));
  }

  Future<void> _pick(TextEditingController c) async {
    final path = await pickFile();
    if (path != null && mounted) c.text = path;
  }

  List<String> get _protoPaths => [
    for (final line in const LineSplitter().convert(_protos.text))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  /// Shows what is in the files before they are saved.
  void _checkProtos() {
    _checking?.cancel();
    _checking = Timer(const Duration(milliseconds: 400), () async {
      final paths = _protoPaths, schema = await compute(ProtoSchema.load, paths);
      if (mounted && listEquals(paths, _protoPaths)) setState(() => _schema = schema);
    });
  }

  Future<void> _addProtos() async {
    final path = await pickFile(folders: true);
    if (path == null || !mounted || _protoPaths.contains(path)) return;
    _protos.text = [..._protoPaths, path].join('\n');
    _checkProtos();
  }

  Future<void> _run(Future<void> Function() work) async {
    final gone = AppLocalizations.of(context).goneNow;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await work();
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on IOException {
      if (mounted) setState(() => _error = gone); // what was typed stays
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() => _run(() async {
    await widget.session.connected.saveSettings(
      Settings(
        upstream: _kind == 'custom' ? _address.text.trim() : _kind,
        passthrough: const LineSplitter().convert(_hosts.text),
        clientCerts: [for (final c in _certs) c.value],
        reverse: [
          for (final r in _reverse)
            if (r.value.to.isNotEmpty) r.value,
        ],
        keepSession: _keep,
      ),
    );
    unawaited(widget.session.protos.use(_protoPaths));
    if (mounted) closeSheet(context);
  });

  String get _version => (widget.session.status?.version ?? '').replaceFirst(RegExp('^v'), '');

  Future<void> _trust(bool on) => _run(() async {
    final s = widget.session;
    if (on) {
      await s.connected.trustCertificate();
    } else {
      // Without trust, HTTPS would fail in every app while capturing.
      if (s.status?.systemProxy == 'on') await s.capture(false);
      await s.connected.untrustCertificate();
    }
    final now = await widget.session.connected.certificate();
    if (mounted) setState(() => _certificate = now);
    await widget.session.loadCertificate();
  });

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), c = _certificate;
    Widget heading(String title, String help) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Type.strong),
          if (help.isNotEmpty) Text(help, style: Type.small.copyWith(color: p.faint)),
        ],
      ),
    );
    const gap = SizedBox(height: 24);
    Widget file(String label, TextEditingController c, String hint) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Field(label: label, controller: c, hint: hint, mono: true),
          ),
          if (hasFileDialogs) ...[
            const SizedBox(width: 10),
            TextButton(onPressed: () => unawaited(_pick(c)), child: Text(t.choose)),
          ],
        ],
      ),
    );
    Widget clientCert(_CertFields c) => Container(
      key: c == _certs.last ? _newCert : ObjectKey(c),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 12),
      decoration: BoxDecoration(
        borderRadius: Sizes.radius,
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Field(label: t.clientCertHost, controller: c.host, hint: 'api.example.com', mono: true),
              ),
              const SizedBox(width: 10),
              IconButton(
                tooltip: t.removeClientCert,
                icon: const Icon(CupertinoIcons.minus, size: 13),
                onPressed: () => setState(() {
                  _certs.remove(c);
                  _removed.add(c);
                }),
              ),
            ],
          ),
          file(t.clientCertFile, c.cert, 'client.pem'),
          file(t.clientKeyFile, c.key, t.clientKeyInCert),
        ],
      ),
    );
    Widget reverse(_ReverseFields r) => Padding(
      key: ObjectKey(r),
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SizedBox(
                width: 90,
                child: Field(
                  label: t.reversePort,
                  controller: r.port,
                  hint: '9001',
                  mono: true,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Field(
                  label: t.reverseTo,
                  controller: r.to,
                  hint: 'https://api.example.com',
                  mono: true,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              CopyButton(() => 'http://127.0.0.1:${r.value.port}', tooltip: t.copyReverse),
              IconButton(
                tooltip: t.removeReverse,
                icon: const Icon(CupertinoIcons.minus, size: 13),
                onPressed: () => setState(() {
                  _reverse.remove(r);
                  _removedReverse.add(r);
                }),
              ),
            ],
          ),
          if (r.problem.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(r.problem, style: Type.small.copyWith(color: p.warning)),
            ),
        ],
      ),
    );
    return Sheet(
      title: t.settings,
      width: 620,
      height: 600,
      error: _error,
      actions: [
        TextButton(onPressed: () => closeSheet(context), child: Text(t.cancel)),
        FilledButton(
          onPressed: _busy || _kind == 'custom' && _address.text.trim().isEmpty ? null : () => unawaited(_save()),
          child: Text(t.save),
        ),
      ],
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            heading(t.appearance, ''),
            Align(
              alignment: Alignment.centerLeft,
              child: Segments(
                options: [('dark', t.dark), ('light', t.light), ('system', t.likeSystem)],
                selected: widget.session.prefs.appearance.value,
                // Shows at once, so there is nothing to save.
                onSelect: (v) => setState(() {
                  widget.session.prefs
                    ..appearance.value = v
                    ..save();
                }),
              ),
            ),
            gap,
            heading(t.themeColour, ''),
            _Themes(
              selected: widget.session.prefs.theme.value,
              onSelect: (v) => setState(() {
                widget.session.prefs
                  ..theme.value = v
                  ..save();
              }),
            ),
            gap,
            heading(t.onQuit, t.onQuitHelp),
            Align(
              alignment: Alignment.centerLeft,
              child: Segments(
                options: [(false, t.deleteRequests), (true, t.keepRequests)],
                selected: _keep,
                onSelect: (v) => setState(() => _keep = v),
              ),
            ),
            gap,
            heading(t.upstream, t.upstreamHelp),
            Align(
              alignment: Alignment.centerLeft,
              child: Segments(
                options: [('auto', t.upstreamAuto), ('direct', t.upstreamDirect), ('custom', t.upstreamCustom)],
                selected: _kind,
                onSelect: (v) => setState(() => _kind = v),
              ),
            ),
            if (_kind == 'custom') ...[
              const SizedBox(height: 8),
              Field(
                controller: _address,
                hint: 'http://127.0.0.1:7890',
                mono: true,
                autofocus: true,
                onChanged: (_) => setState(() {}),
              ),
            ],
            gap,
            heading(t.reverse, t.reverseHelp),
            for (final r in _reverse) reverse(r),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(onPressed: _addReverse, child: Text(t.addReverse)),
            ),
            gap,
            heading(t.passthrough, t.passthroughHelp),
            SizedBox(
              height: 110,
              child: Field(controller: _hosts, hint: 'bank.example.com', mono: true, fill: true),
            ),
            gap,
            heading(t.clientCerts, t.clientCertsHelp),
            for (final c in _certs) clientCert(c),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(onPressed: _addCert, child: Text(t.addClientCert)),
            ),
            gap,
            KeyedSubtree(key: _protosPart, child: heading(t.protos, t.protosHelp)),
            SizedBox(
              height: 74,
              child: Field(
                controller: _protos,
                hint: '/Users/me/project/proto',
                mono: true,
                fill: true,
                onChanged: (_) => _checkProtos(),
              ),
            ),
            if (_protoPaths.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  [
                    t.protosRead(_schema.files, _schema.own.length),
                    if (_schema.problems.isNotEmpty)
                      t.protosUnread(
                        '${_schema.problems.take(3).join(', ')}${_schema.problems.length > 3 ? ' … +${_schema.problems.length - 3}' : ''}',
                      ),
                  ].join('\n'),
                  style: Type.small.copyWith(color: _schema.problems.isEmpty ? p.faint : p.warning),
                ),
              ),
            if (hasFileDialogs) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(onPressed: () => unawaited(_addProtos()), child: Text(t.addProtoPath)),
              ),
            ],
            gap,
            heading(t.updates, [if (_version.isNotEmpty) t.thisVersion(_version), t.updatesHelp].join('\n')),
            Align(
              alignment: Alignment.centerLeft,
              child: Segments(
                options: [(true, t.updatesOn), (false, t.updatesOff)],
                selected: widget.session.updates.on,
                onSelect: (v) => setState(() => widget.session.updates.turn(v)),
              ),
            ),
            gap,
            heading(
              t.certificate,
              '${c.trusted ? t.trusted : t.notTrusted}\n'
              '${t.expires(MaterialLocalizations.of(context).formatShortDate(c.expires.toLocal()))}',
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.fingerprint, style: Type.small.copyWith(color: p.faint)),
                      SelectableText(c.fingerprint, style: Type.mono),
                    ],
                  ),
                ),
                CopyButton(() => c.fingerprint),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: SelectableText(c.path, style: Type.mono, maxLines: 2, minLines: 1)),
                CopyButton(() => c.path),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: _busy ? null : () => unawaited(_trust(!c.trusted)),
                child: Text(c.trusted ? t.untrust : t.trust),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The colours to choose from, and the name of the chosen one.
class _Themes extends StatelessWidget {
  const _Themes({required this.selected, required this.onSelect});

  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final names = {
      'green': t.themeGreen,
      'cyan': t.themeCyan,
      'blue': t.themeBlue,
      'purple': t.themePurple,
      'pink': t.themePink,
    };
    Widget dot(String theme) {
      final (light, night) = Palette.themes[theme]!;
      final own = dark ? night : light;
      return Tooltip(
        message: names[theme],
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          selected: theme == selected,
          label: names[theme],
          child: InkWell(
            onTap: () => onSelect(theme),
            hoverColor: p.hover,
            focusColor: p.raised,
            customBorder: const CircleBorder(),
            mouseCursor: SystemMouseCursors.basic,
            child: SizedBox.square(
              dimension: Sizes.control,
              child: Center(
                child: Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(color: own.accent, shape: BoxShape.circle),
                  child: theme == selected ? Icon(CupertinoIcons.checkmark, size: 11, color: own.onAccent) : null,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        for (final theme in Prefs.themes) dot(theme),
        const SizedBox(width: 8),
        ExcludeSemantics(
          child: Text(names[selected]!, style: TextStyle(color: p.faint)),
        ),
      ],
    );
  }
}

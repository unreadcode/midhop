import 'dart:convert';

import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../l10n/app_localizations.dart';
import 'copy_button.dart';
import 'palette.dart';
import 'segments.dart';

enum _Mode { formatted, text, hex }

class BodyView extends StatefulWidget {
  const BodyView({super.key, required this.info, required this.data, required this.header, required this.running});

  final BodyInfo info;
  final BodyData data;
  final String header;
  final bool running;

  @override
  State<BodyView> createState() => _BodyViewState();
}

class _BodyViewState extends State<BodyView> {
  _Mode? _chosen;
  late bool _binary;
  late String _text;
  String? _json;
  List<String> _lines = const [];

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(BodyView old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data) _read();
  }

  void _read() {
    final bytes = widget.data.bytes;
    _binary = widget.data.encoding.isNotEmpty || looksBinary(bytes);
    _text = _binary ? '' : utf8.decode(bytes, allowMalformed: true);
    final start = _text.trimLeft();
    _json = start.startsWith('{') || start.startsWith('[') ? indentJson(_text) : null;
    _split();
  }

  void _split() => _lines = splitLines(_mode == _Mode.formatted ? _json ?? _text : _text);

  bool get _image => RegExp(
    r'^content-type:\s*image/(png|jpe?g|gif|webp|bmp)',
    multiLine: true,
    caseSensitive: false,
  ).hasMatch(widget.header);

  _Mode get _mode {
    final options = _options;
    return _chosen != null && options.contains(_chosen) ? _chosen! : options.first;
  }

  List<_Mode> get _options => [
    if (_json != null || (_image && widget.data.encoding.isEmpty)) _Mode.formatted,
    if (!_binary) _Mode.text,
    _Mode.hex,
  ];

  String _shown() {
    final bytes = widget.data.bytes;
    return switch (_mode) {
      _Mode.formatted => _json ?? _text,
      _Mode.text => _text,
      _Mode.hex => [for (var i = 0; i * 16 < bytes.length; i++) hexLine(bytes, i)].join('\n'),
    };
  }

  Widget _line(Palette p, int i, _Mode mode) {
    if (mode == _Mode.hex) return Text(hexLine(widget.data.bytes, i), style: Type.mono, maxLines: 1, softWrap: false);
    if (mode == _Mode.text) return Text(_lines[i], style: Type.mono);
    return Text.rich(
      TextSpan(
        children: [
          for (final (part, text) in jsonParts(_lines[i]))
            TextSpan(
              text: text,
              style: TextStyle(
                color: switch (part) {
                  JsonPart.name => p.codeName,
                  JsonPart.text => p.codeText,
                  JsonPart.value => p.codeValue,
                  JsonPart.mark => p.faint,
                },
              ),
            ),
        ],
      ),
      style: Type.mono,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final info = widget.info, bytes = widget.data.bytes;
    if (bytes.isEmpty) {
      return Center(
        child: Text(widget.running ? t.waiting : t.noBody, style: TextStyle(color: p.faint)),
      );
    }
    final notes = [
      if (widget.data.encoding.isNotEmpty) t.encoded(widget.data.encoding),
      if (info.truncated == 'limit') t.cutLimit(formatSize(info.stored), formatSize(info.size)),
      if (info.truncated == 'queue') t.cutQueue,
      if (bytes.length >= 1000000) t.partShown(formatSize(bytes.length)),
    ];
    final mode = _mode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 0),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Segments(
                    quiet: true,
                    options: [
                      for (final m in _options)
                        (
                          m,
                          switch (m) {
                            _Mode.formatted => t.formatted,
                            _Mode.text => t.text,
                            _Mode.hex => t.hex,
                          },
                        ),
                    ],
                    selected: mode,
                    onSelect: (m) => setState(() {
                      _chosen = m;
                      _split();
                    }),
                  ),
                ),
              ),
              // An image has no text to copy.
              if (mode != _Mode.formatted || _json != null) CopyButton(_shown),
            ],
          ),
        ),
        for (final n in notes)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(n, style: Type.small.copyWith(color: p.warning)),
          ),
        Expanded(
          child: mode == _Mode.formatted && _json == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Image.memory(
                      bytes,
                      fit: BoxFit.scaleDown,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => Text(t.noBody),
                    ),
                  ),
                )
              : SelectionArea(
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    itemCount: mode == _Mode.hex ? (bytes.length + 15) ~/ 16 : _lines.length,
                    itemBuilder: (_, i) => _line(p, i, mode),
                  ),
                ),
        ),
      ],
    );
  }
}

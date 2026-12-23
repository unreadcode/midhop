import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/tokens.dart';
import '../l10n/app_localizations.dart';
import 'app_icon.dart';
import 'palette.dart';
import 'timeline_bar.dart';

/// Marks the name of a value that belongs to the row above.
const _indent = '    ';

/// Long values are cut here. The headers have all of them.
String _short(String value) => value.length <= 300 ? value : '${value.substring(0, 300)}…';

/// Everything about a request but its headers and content, in groups that can
/// be closed.
class Overview extends StatefulWidget {
  const Overview(this.detail, {super.key});

  final Detail detail;

  @override
  State<Overview> createState() => _OverviewState();
}

enum _Group { tokens, app, time, size, sent, set, link, tls, cert, ciphers }

class _OverviewState extends State<Overview> {
  // Kept while moving through the list.
  static final _closed = <_Group>{_Group.ciphers};

  void _toggle(_Group group) => setState(() => _closed.remove(group) || _closed.add(group));

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), d = widget.detail;
    final failed = d.error.isNotEmpty, waited = d.firstByte > Duration.zero;
    final type = contentType(d.responseHeader), grpc = grpcStatus(d.responseHeader);
    final (state, colour) = d.held.isNotEmpty
        ? (d.held == 'request' ? t.heldRequest : t.heldResponse, p.warning)
        : failed
        ? (t.failed, p.danger)
        : d.fault != null
        ? (d.fault!.partial ? (t.partlyFailed, p.warning) : (t.failed, p.danger))
        : d.done
        ? (t.completed, null)
        : (t.receiving, p.accent);
    final link = d.link, tls = link?.tls;
    (String, String, Color?) part(String name, String? value) => ('$_indent$name', value ?? '', null);
    final at = d.start ?? DateTime.now();
    List<(String, String, Color?)> token(Token token) {
      final (state, colour) = switch (token.state(at, DateTime.now())) {
        TokenState.valid => (t.tokenValid, p.success),
        TokenState.unlimited => (t.tokenUnlimited, null),
        TokenState.early => (t.tokenEarly, p.danger),
        TokenState.expired => (t.tokenExpired, p.danger),
        TokenState.expiredSince => (t.tokenExpiredSince, p.warning),
      };
      return [
        (t.tokenIn, token.places.join(', '), null),
        if (token.user case final user?) ...[
          part(t.userName, user),
          part(t.password, token.password),
        ] else ...[
          part(t.certAlgorithm, token.algorithm),
          if (token.claims case final claims?) ...[
            ('$_indent${t.fieldState}', state, colour),
            for (final (name, value) in claims) part(name, _short(value)),
          ] else
            part(t.fieldState, token.encrypted ? t.tokenEncrypted : t.tokenUnreadable),
        ],
      ];
    }

    List<(String, String, Color?)> cookie(SetCookie c) => [
      (c.name, _short(c.value), null),
      part(t.cookieFor, '${c.subdomains ? '*.' : ''}${c.host}${c.path}'),
      part(t.cookieUntil, switch (c.until) {
        _ when c.deletes => t.cookieDeleted,
        final until? => formatDate(until.toLocal()),
        null => t.cookieSession,
      }),
      if (c.httpOnly || c.secure || c.sameSite.isNotEmpty)
        part(
          t.cookieLimits,
          [
            if (c.httpOnly) 'HttpOnly',
            if (c.secure) 'Secure',
            if (c.sameSite.isNotEmpty) 'SameSite=${c.sameSite}',
          ].join(', '),
        ),
      if (c.problem case final problem?)
        (
          '$_indent${t.cookieRefused}',
          switch (problem) {
            CookieProblem.insecure => t.cookieInsecure,
            CookieProblem.crossSite => t.cookieCrossSite,
            CookieProblem.prefix => t.cookiePrefix,
            CookieProblem.domain => t.cookieDomain(c.host),
            CookieProblem.size => t.cookieSize,
          },
          p.warning,
        ),
    ];
    final groups = [
      (_Group.tokens, t.tokens, [for (final found in findTokens(d)) ...token(found)]),
      (
        _Group.app,
        t.fieldApp,
        [
          if (d.app.isNotEmpty) (t.ruleName, d.app, null),
          if (d.appPath.isNotEmpty) (t.location, d.appPath, null),
          if (d.pid > 0) (t.processId, '${d.pid}', null),
        ],
      ),
      (
        _Group.time,
        t.timing,
        [
          if (d.start case final start?) (t.started, formatClock(start), null),
          if (d.reused) (t.connecting, t.reusedConnection, null),
          if (d.setup case final s?) ...[
            (t.connecting, '${formatTime(s.total)}${s.before ? ' (${t.beforeRequest})' : ''}', null),
            if (d.via.isNotEmpty) part('DNS', t.dnsByUpstream),
            for (final (name, time) in setupSteps(t, s)) part(name, formatTime(time)),
          ],
          if (waited) (t.waited, formatTime(d.setup?.waited(d.firstByte) ?? d.firstByte), null),
          if (waited && d.done) (t.receivedIn, formatTime(d.duration - d.firstByte), null),
          if (d.done) (t.totalTime, formatTime(d.duration), null),
        ],
      ),
      (
        _Group.size,
        t.size,
        [
          (t.requestHeaders, formatSize(d.requestHeader.length), null),
          (t.fieldRequestBody, formatSize(d.request.size), null),
          (t.responseHeaders, formatSize(d.responseHeader.length), null),
          (t.fieldResponseBody, formatSize(d.response.size), null),
        ],
      ),
      (
        _Group.sent,
        t.cookiesSent,
        [for (final (name, value) in sentCookies(d.requestHeader)) (name, _short(value), null)],
      ),
      (_Group.set, t.cookiesSet, [for (final c in setCookies(d.responseHeader, d.url, at)) ...cookie(c)]),
      (
        _Group.link,
        t.connection,
        [
          if (link != null) ('ID', '${link.id}', null),
          if (link?.at case final at?) (t.timing, formatDate(at), null),
          (t.frontSide, '', null),
          part(t.clientEnd, d.client),
          part(t.serverEnd, link?.local),
          if (link != null && link.out.isNotEmpty) ...[
            (t.backSide, '', null),
            part(t.clientEnd, link.out),
            part(t.serverEnd, d.via.isEmpty ? d.server : d.via),
          ],
        ],
      ),
      (
        _Group.tls,
        'TLS',
        [
          if (tls != null) ...[
            if (tls.sni.isNotEmpty) ('SNI', tls.sni, null),
            if (tls.alpn.isNotEmpty) ('ALPN', tls.alpn.join(', '), null),
            if (tls.ciphers.isNotEmpty) (t.cipherList, t.cipherCount(tls.ciphers.length), null),
            if (!_closed.contains(_Group.ciphers))
              for (final (i, name) in tls.ciphers.indexed) part('${i + 1}', name),
            if (tls.version.isNotEmpty) ...[
              (t.withServer, '', null),
              part(t.tlsVersion, tls.version),
              if (tls.proto.isNotEmpty) part(t.chosenAlpn, tls.proto),
              part(t.chosenCipher, tls.cipher),
            ],
            if (tls.asked)
              (t.clientCert, tls.sent.isEmpty ? t.clientCertMissing : tls.sent, tls.sent.isEmpty ? p.warning : null),
            if (tls.clientVersion.isNotEmpty) ...[
              (t.withClient, '', null),
              part(t.tlsVersion, tls.clientVersion),
              part(t.chosenCipher, tls.clientCipher),
            ],
          ],
        ],
      ),
      (
        _Group.cert,
        t.serverCertificate,
        [
          if (tls?.cert case final cert?) ...[
            for (final (who, name) in [(t.certSubject, cert.subject), (t.certIssuer, cert.issuer)]) ...[
              (who, '', null),
              for (final (what, value) in [
                (t.certCommon, name.common),
                (t.certCountry, name.country),
                (t.certState, name.state),
                (t.certLocality, name.locality),
                (t.certOrg, name.org),
                (t.certUnit, name.unit),
              ])
                if (value.isNotEmpty) part(what, value),
            ],
            if (cert.names.isNotEmpty) (t.certNames, cert.names.join(', '), null),
            if (cert.from case final at?) (t.certFrom, formatDate(at), null),
            if (cert.until case final at?) (t.certUntil, formatDate(at), at.isBefore(DateTime.now()) ? p.danger : null),
            (t.certSerial, cert.serial, null),
            (t.certAlgorithm, cert.algorithm, null),
            (t.fingerprint, cert.sha256, null),
          ],
        ],
      ),
    ];
    Widget row((String, String, Color?) r, [_Group? group]) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 124,
            child: Text(r.$1, style: TextStyle(color: p.faint)),
          ),
          const SizedBox(width: 12),
          if (group == _Group.app && r.$1 == t.ruleName) ...[
            Padding(padding: const EdgeInsets.only(top: 2), child: AppIcon(d.appPath, size: 14)),
            const SizedBox(width: 6),
          ],
          if (group == _Group.tls && r.$1 == t.cipherList)
            _More(r.$2, open: !_closed.contains(_Group.ciphers), onTap: () => _toggle(_Group.ciphers))
          else
            Expanded(
              child: Text(r.$2, style: Type.figures.copyWith(color: r.$3)),
            ),
        ],
      ),
    );
    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.only(top: 5, bottom: 8),
        children: [
          for (final r in [
            (t.fieldState, state, colour),
            if (d.method.isNotEmpty) (t.method, d.method, null),
            if (d.op.isNotEmpty) (t.fieldOperation, d.op, null),
            if (d.proto.isNotEmpty) (t.fieldProto, d.proto, null),
            if (d.status > 0)
              (t.statusCode, '${d.status}', d.status >= 400 ? signalColor(p, status: d.status, failed: failed) : null),
            if (grpc case (final code, final message)) ...[
              (t.grpcStatus, grpcName(code), code > 0 ? p.danger : null),
              if (message.isNotEmpty) (t.grpcMessage, message, null),
            ],
            if (d.fault case final fault?) ...[
              for (final e in fault.errors) ...[
                (t.faultOf(fault.kind), e.message.isEmpty ? '?' : e.message, fault.partial ? p.warning : p.danger),
                if (e.path.isNotEmpty) ('$_indent${t.faultField}', e.path, null),
                if (e.code.isNotEmpty) ('$_indent${t.faultCode}', e.code, null),
              ],
              if (fault.count > fault.errors.length) ('', t.moreFaults(fault.count - fault.errors.length), null),
            ],
            if (d.server.isNotEmpty) (t.serverAddress, d.server, null),
            if (d.via.isNotEmpty) (t.upstream, d.via, null),
            if (type.isNotEmpty) (t.contentType, type, null),
            if (d.sentTo.isNotEmpty) (t.sentToName, d.sentTo, null),
            if (d.rules.isNotEmpty) (t.rules, d.rules.join(', '), null),
          ])
            row(r),
          for (final (group, name, rows) in groups)
            if (rows.isNotEmpty) ...[
              _GroupHead(name, open: !_closed.contains(group), onTap: () => _toggle(group)),
              if (!_closed.contains(group))
                for (final r in rows) row(r, group),
            ],
        ],
      ),
    );
  }
}

class _GroupHead extends StatelessWidget {
  const _GroupHead(this.name, {required this.open, required this.onTap});

  final String name;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Semantics(
        button: true,
        expanded: open,
        child: Material(
          color: p.band,
          child: InkWell(
            onTap: onTap,
            hoverColor: p.hover,
            mouseCursor: SystemMouseCursors.basic,
            child: SizedBox(
              height: 26,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: SelectionContainer.disabled(
                  child: Row(
                    children: [
                      Expanded(child: Text(name, style: Type.strong)),
                      Icon(open ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right, size: 11, color: p.faint),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A value that shows the rows below it when clicked.
class _More extends StatelessWidget {
  const _More(this.text, {required this.open, required this.onTap});

  final String text;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SelectionContainer.disabled(
      child: Semantics(
        button: true,
        expanded: open,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Row(
            children: [
              Text(text, style: Type.figures),
              const SizedBox(width: 6),
              Icon(open ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right, size: 10, color: p.faint),
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Cookie;

import 'package:flutter/foundation.dart';

import 'client.dart';
import 'models.dart';
import 'request_parts.dart';
import 'session.dart';
import 'tokens.dart';

/// A cookie that goes along with requests from here.
class Cookie {
  Cookie._(
    this.name,
    this.value, {
    required this.host,
    required this.path,
    required this.subdomains,
    required this.secure,
    this.until,
  });

  factory Cookie.fromJson(Map<String, dynamic> j) {
    final c = Cookie._(
      j['name'] as String,
      j['value'] as String,
      host: j['host'] as String,
      path: j['path'] as String,
      subdomains: j['subdomains'] as bool,
      secure: j['secure'] as bool,
      until: j['until'] == null ? null : DateTime.parse(j['until'] as String),
    );
    return c._clean ? c : throw const FormatException('cookie');
  }

  Map<String, Object> toJson() => {
    'name': name,
    'value': value,
    'host': host,
    'path': path,
    'subdomains': subdomains,
    'secure': secure,
    'until': ?until?.toUtc().toIso8601String(),
  };

  final String name, value, host, path;
  final bool subdomains, secure;

  /// Null if a browser would keep it until it is closed.
  final DateTime? until;

  String get _pair => name.isEmpty ? value : '$name=$value';

  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  /// Whether a header can have it.
  bool get _clean => !_pair.contains(_control);

  bool _expired(DateTime at) => until != null && !until!.isAfter(at);

  bool _replaces(Cookie c) => name == c.name && host == c.host && path == c.path;

  bool _same(Cookie c) =>
      _replaces(c) && value == c.value && subdomains == c.subdomains && secure == c.secure && until == c.until;

  bool _isFor(Uri to, DateTime at) =>
      !_expired(at) &&
      (hostOf(to) == host || subdomains && _within(hostOf(to), host)) &&
      _covers(path, to.path.isEmpty ? '/' : to.path) &&
      (!secure || isSafe(to));

  static bool _within(String host, String domain) => host.endsWith('.$domain') && !_isAddress(host);

  static bool _isAddress(String host) => InternetAddress.tryParse(host) != null;

  /// "/a" covers "/a" and "/a/b", but not "/ab".
  static bool _covers(String path, String at) =>
      at == path || at.startsWith(path) && (path.endsWith('/') || at[path.length] == '/');
}

/// Cookies by the rules of RFC 6265. There is no list of public suffixes, so
/// a server below "co.uk" can set one for all of "co.uk".
class CookieJar {
  CookieJar([Iterable<Cookie> cookies = const []]) : _all = [...cookies];

  static const _mostOfHost = 180, _most = 3000, _longest = 4096;

  /// The oldest first.
  final List<Cookie> _all;

  List<Cookie> at(DateTime now) => [
    for (final c in _all)
      if (!c._expired(now)) c,
  ];

  /// The value of the header for a request to [url], or empty.
  String header(String url, DateTime now) {
    final to = Uri.tryParse(url.trim());
    if (to == null || to.host.isEmpty) return '';
    final all = [
      for (final (i, c) in _all.indexed)
        if (c._isFor(to, now)) (i, c),
    ];
    all.sort((a, b) {
      final longer = b.$2.path.length.compareTo(a.$2.path.length);
      return longer != 0 ? longer : a.$1.compareTo(b.$1);
    });
    return [for (final (_, c) in all) c._pair].join('; ');
  }

  /// Takes what the answer from [url] sets, and tells whether that changed
  /// anything.
  bool take(String responseHeader, String url, DateTime now) {
    final from = Uri.tryParse(url.trim());
    if (from == null || from.host.isEmpty) return false;
    var changed = false;
    for (final set in setCookies(responseHeader, url.trim(), now)) {
      if (_put(set, from, now)) changed = true;
    }
    return changed;
  }

  /// A path the way that addresses have it here: "%7E" is "~", and "%2f" is "%2F".
  static String _written(String path) {
    // No address has ".." in it, so such a path covers none.
    final dot = RegExp('%2e', caseSensitive: false);
    if (path.split('/').any((s) => const {'.', '..'}.contains(s.replaceAll(dot, '.')))) return path;
    final same = Uri.tryParse('http://a${path.replaceAll('?', '%3F').replaceAll('#', '%23')}')?.path ?? '';
    return same.isEmpty ? path : same;
  }

  bool _put(SetCookie set, Uri from, DateTime now) {
    // SameSite is about pages of other sites, and there are none here.
    if (set.problem != null && set.problem != CookieProblem.crossSite) return false;
    if (utf8.encode(set.name).length + utf8.encode(set.value).length > _longest) return false;
    final hidden = set.name.isEmpty && set.value.toLowerCase().startsWith(RegExp('__(host|secure)-'));
    if (hidden || set.name.isEmpty && set.value.isEmpty) return false;
    // All of "com", or a part of an IP address. A host may name itself.
    final itself = set.host == hostOf(from);
    if (!itself && (!set.host.contains('.') || Cookie._isAddress(from.host))) return false;
    final c = Cookie._(
      set.name,
      set.value,
      host: set.host,
      path: _written(set.path),
      subdomains: set.subdomains && set.host.contains('.'),
      secure: set.secure,
      until: set.until,
    );
    if (!c._clean || !c.secure && !isSafe(from) && _all.any((old) => _guards(old, c, now))) return false;
    final i = _all.indexWhere(c._replaces);
    if (set.deletes) {
      if (i >= 0) _all.removeAt(i);
      return i >= 0;
    }
    if (i >= 0) {
      if (_all[i]._same(c)) return false;
      _all[i] = c; // it keeps its age
      return true;
    }
    _all
      ..removeWhere((old) => old._expired(now))
      ..add(c);
    if (_all.where((old) => old.host == c.host).length > _mostOfHost) {
      _all.removeAt(_all.indexWhere((old) => old.host == c.host));
    }
    if (_all.length > _most) _all.removeAt(0);
    return true;
  }

  /// Whether [old] came by HTTPS, and [now] would take its place without.
  static bool _guards(Cookie old, Cookie c, DateTime now) =>
      old.secure &&
      !old._expired(now) &&
      old.name == c.name &&
      (old.host == c.host || Cookie._within(old.host, c.host) || Cookie._within(c.host, old.host)) &&
      Cookie._covers(old.path, c.path);

  bool remove(Cookie c) => _all.remove(c);

  /// Adds those of [other] that do not take the place of one that is here.
  void _join(CookieJar other) => _all.addAll([
    for (final c in other._all)
      if (!_all.any(c._replaces)) c,
  ]);
}

/// The cookies for requests from here, one jar per environment, so that those
/// of a test never go to production. They are kept between runs, also the ones
/// that a browser would forget.
class Cookies extends ChangeNotifier {
  Cookies(this._path) {
    _restore();
  }

  static final _all = Expando<Cookies>();
  static Cookies of(EngineSession session) =>
      _all[session] ??= Cookies('${File(session.favorites).parent.path}${Platform.pathSeparator}cookies.json');

  final String _path;
  final _jars = <String, CookieJar>{};
  Timer? _saving;

  /// Those of an environment, which is empty for none.
  List<Cookie> list(String environment) => _jars[environment]?.at(DateTime.now()) ?? const [];

  String header(String url, String environment) => _jars[environment]?.header(url, DateTime.now()) ?? '';

  /// Whether a request brings its own, which then are the only ones.
  static bool has(Iterable<Pair> headers) => headers.any((h) => h.on && h.name.trim().toLowerCase() == 'cookie');

  /// The [headers] of a request to [url] along with the cookies for it.
  String add(String headers, String url, String environment) {
    final cookies = has(headerPairs(headers)) ? '' : header(url, environment);
    return cookies.isEmpty ? headers : '${headers.trimRight()}\nCookie: $cookies'.trimLeft();
  }

  /// Takes the cookies of an answer. Returns false while there is none yet.
  bool take(Detail d, String url, String environment) {
    // At a breakpoint, the header may still change.
    if (!d.done && (d.status == 0 || d.held.isNotEmpty)) return false;
    final jar = _jars[environment] ?? CookieJar();
    if (jar.take(d.responseHeader, url, DateTime.now())) {
      _jars[environment] = jar;
      _changed();
    }
    return true;
  }

  /// Waits for the answer to the request [id] to [url], and takes its cookies.
  /// They go to the [environment] that it was sent with. The end of the answer
  /// does not matter, as a stream may have none.
  Future<void> follow(EngineSession session, EngineClient client, int id, String url, String environment) async {
    try {
      for (var pause = 20; !take(await client.record(id), url, environment); pause = pause < 1000 ? pause * 2 : 1000) {
        await Future<void>.delayed(Duration(milliseconds: pause));
        if (session.client != client) return; // IDs start over
      }
    } on EngineError catch (e) {
      debugPrint('cookies: ${e.code}'); // the record was removed
    } on IOException {
      // The session reports a lost engine.
    }
  }

  void remove(String environment, Cookie c) {
    if (_jars[environment]?.remove(c) ?? false) _changed();
  }

  void clear(String environment) {
    if (_jars.remove(environment) != null) _changed();
  }

  /// Environments have new names, or are gone where that is null. Under a name
  /// that has cookies, too, these stay as they are.
  void renamed(Map<String, String?> names) {
    final moved = {for (final name in names.keys) name: ?(names[name] == name ? null : _jars[name])};
    if (moved.isEmpty) return;
    moved.keys.forEach(_jars.remove);
    for (final MapEntry(:key, :value) in moved.entries) {
      if (names[key] case final now?) (_jars[now] ??= CookieJar())._join(value);
    }
    _changed();
  }

  void _changed() {
    // Soon, once for everything that comes in a row.
    _saving?.cancel();
    _saving = Timer(const Duration(milliseconds: 500), saveNow);
    notifyListeners();
  }

  void saveNow() {
    if (_saving == null) return;
    _saving!.cancel();
    _saving = null;
    final file = File(_path), fresh = File('$_path.new');
    final jars = {
      for (final name in _jars.keys)
        if (list(name) case final all when all.isNotEmpty) name: all,
    };
    try {
      if (jars.isEmpty) {
        if (file.existsSync()) file.deleteSync();
        return;
      }
      if (fresh.existsSync()) fresh.deleteSync();
      fresh.createSync(exclusive: true);
      // Before there is anything in it to read. The folder is private, too.
      if (!Platform.isWindows && Process.runSync('chmod', ['600', fresh.path]).exitCode != 0) {
        throw FileSystemException('cannot be made private', fresh.path);
      }
      // An old one is better than half of a new one.
      fresh
        ..writeAsStringSync(jsonEncode({'environments': jars}), flush: true)
        ..renameSync(_path);
    } on FileSystemException catch (e) {
      debugPrint('cookies: ${e.message}');
    } on ProcessException catch (e) {
      debugPrint('cookies: ${e.message}');
    }
  }

  void _restore() {
    final file = File(_path);
    if (!file.existsSync()) return;
    try {
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final jars = {
        for (final MapEntry(:key, :value) in (j['environments'] as Map<String, dynamic>).entries)
          key: CookieJar([for (final c in value as List) Cookie.fromJson(c as Map<String, dynamic>)]),
      };
      _jars.addAll(jars);
    } on Object catch (e) {
      debugPrint('cookies: ${e.runtimeType}'); // not what is in them
      try {
        file.renameSync('$_path.bad');
      } on FileSystemException {
        // Then it is written over.
      }
    }
  }
}

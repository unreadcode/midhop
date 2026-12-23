import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'palette.dart';

/// The addresses of this computer that other devices may reach, each with the
/// name of its network interface.
typedef Addresses = Future<List<(String, String)>> Function();

Future<List<(String, String)>> _ownAddresses() async => [
  for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
    for (final a in i.addresses) (a.address, i.name),
];

/// Replaced in tests.
Addresses ownAddresses = _ownAddresses;

/// Opens the addresses to choose from: this computer only, or one that other
/// devices can use.
class AddressMenu extends StatefulWidget {
  const AddressMenu({
    super.key,
    required this.address,
    required this.shared,
    required this.onShare,
    required this.onCopy,
    required this.onPhone,
    required this.builder,
  });

  /// The address on this computer, and the one for others or "".
  final String address, shared;

  /// Gets an IP address, or "" for this computer only.
  final ValueChanged<String> onShare;
  final VoidCallback onCopy;

  /// Shows how to set up another device.
  final VoidCallback onPhone;
  final Widget Function(VoidCallback open) builder;

  @override
  State<AddressMenu> createState() => _AddressMenuState();
}

class _AddressMenuState extends State<AddressMenu> {
  final _menu = MenuController();
  List<(String, String)> _addresses = const [];

  Future<void> _open() async {
    if (_menu.isOpen) return _menu.close();
    // Networks come and go, so this looks every time.
    var found = const <(String, String)>[];
    try {
      found = await ownAddresses();
    } on OSError catch (e) {
      debugPrint('addresses: $e');
    } on SocketException catch (e) {
      debugPrint('addresses: $e');
    }
    if (!mounted) return;
    setState(() => _addresses = found);
    _menu.open();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final port = widget.address.substring(widget.address.lastIndexOf(':') + 1);
    Widget choice(String address, String about, String ip) {
      final chosen = address == (widget.shared.isEmpty ? widget.address : widget.shared);
      return MenuItemButton(
        onPressed: chosen ? () {} : () => widget.onShare(ip),
        leadingIcon: Icon(CupertinoIcons.checkmark, size: 12, color: chosen ? p.accent : Colors.transparent),
        trailingIcon: Padding(
          padding: const EdgeInsets.only(left: 16),
          child: Text(about, style: Type.small.copyWith(color: p.faint)),
        ),
        child: Text(address, style: Type.figures),
      );
    }

    return MenuAnchor(
      controller: _menu,
      consumeOutsideTap: true,
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        choice(widget.address, t.thisComputer, ''),
        for (final (ip, name) in _addresses) choice('$ip:$port', name, ip),
        // One that is gone can still be left.
        if (widget.shared.isNotEmpty && !_addresses.any((a) => '${a.$1}:$port' == widget.shared))
          choice(widget.shared, t.addressGone, ''),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: Text(_addresses.isEmpty ? t.noNetwork : t.shareHelp, style: Type.small.copyWith(color: p.faint)),
          ),
        ),
        const Divider(height: 9),
        MenuItemButton(onPressed: widget.onCopy, leadingIcon: const SizedBox(width: 12), child: Text(t.copyAddress)),
        MenuItemButton(onPressed: widget.onPhone, leadingIcon: const SizedBox(width: 12), child: Text('${t.phone}…')),
      ],
      builder: (_, _, _) => widget.builder(() => unawaited(_open())),
    );
  }
}

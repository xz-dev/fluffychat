// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/matrix_locals.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/start_hidden.dart';
import 'package:fluffychat/widgets/app_lock.dart';
import 'package:fluffychat/widgets/fluffy_chat_app.dart';
import 'package:fluffychat/widgets/matrix.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:provider/provider.dart';
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart';

/// When [AppSettings.minimizeToTray] is enabled, closing the window only hides
/// it and a tray icon offers the latest chats, "open" and "quit".
class DesktopTray extends StatefulWidget {
  final Widget child;

  const DesktopTray({required this.child, super.key});

  static _DesktopTrayState? _instance;

  static Future<void> setEnabled(bool enabled) =>
      _instance?._setEnabled(enabled) ?? Future.value();

  static bool get isActive => _instance?._trayIcon != null;

  static Future<void> showWindow() =>
      _instance?._showWindow() ?? Future.value();

  @override
  State<DesktopTray> createState() => _DesktopTrayState();
}

class _DesktopTrayState extends State<DesktopTray> with WindowListener {
  tray.TrayIcon? _trayIcon;
  // The native menu and its items must stay reachable while they are shown.
  // ignore: unused_field
  List<Object> _menuHandles = [];
  final _syncSubscriptions = <StreamSubscription<SyncUpdate>>[];
  Timer? _refreshTimer;
  String? _menuSignature;

  @override
  void initState() {
    super.initState();
    if (!PlatformInfos.isDesktop) return;
    // Widget tests run on Linux without window_manager or a tray host.
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    DesktopTray._instance = this;
    try {
      windowManager.addListener(this);
      // On macOS closing the window only hides it, like most macOS apps do.
      if (PlatformInfos.isMacOS) windowManager.setPreventClose(true);
    } catch (e, s) {
      Logs().w('Unable to initialize desktop window hooks', e, s);
      return;
    }
    // L10n is not available in initState.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (AppSettings.minimizeToTray.value) await _setEnabled(true);
      if ((startHiddenRequested || AppSettings.startHidden.value) &&
          _trayIcon == null) {
        await _showWindow();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!PlatformInfos.isDesktop || _trayIcon == null) return;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    _scheduleRefresh();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    for (final subscription in _syncSubscriptions) {
      subscription.cancel();
    }
    if (PlatformInfos.isDesktop &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      DesktopTray._instance = null;
      windowManager.removeListener(this);
      _removeTrayIcon();
    }
    super.dispose();
  }

  void _removeTrayIcon() {
    _trayIcon?.setVisible(false);
    _trayIcon?.dispose();
    _trayIcon = null;
    _menuHandles = [];
    _menuSignature = null;
  }

  Future<bool> _hasTrayHost() async {
    if (!tray.TrayManager.instance.isSupported()) return false;
    if (!PlatformInfos.isLinux) return true;
    // TrayManager.isSupported() only checks the session bus. Linux tray icons
    // are StatusNotifierItems and stay invisible without a watcher.
    // https://github.com/krille-chan/fluffychat/pull/4223
    final client = DBusClient.session();
    try {
      if (await client.nameHasOwner('org.kde.StatusNotifierWatcher')) {
        return true;
      }
      return await client.nameHasOwner('com.canonical.StatusNotifierWatcher');
    } catch (e, s) {
      Logs().w('Unable to query the system tray host', e, s);
      return false;
    } finally {
      await client.close();
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    _removeTrayIcon();
    for (final subscription in _syncSubscriptions) {
      await subscription.cancel();
    }
    _syncSubscriptions.clear();
    // Without a tray (e.g. GNOME without AppIndicator) a hidden window could
    // not be brought back.
    if (enabled && !await _hasTrayHost()) {
      Logs().w('System tray is not supported on this desktop');
      enabled = false;
    }
    if (!PlatformInfos.isMacOS) {
      try {
        await windowManager.setPreventClose(enabled);
      } catch (e, s) {
        Logs().w('Unable to change close-to-tray behavior', e, s);
        if (startHiddenRequested || AppSettings.startHidden.value) {
          await _showWindow();
        }
        return;
      }
    }
    if (!enabled || !mounted) {
      if (startHiddenRequested || AppSettings.startHidden.value) {
        await _showWindow();
      }
      return;
    }

    final trayIcon = tray.TrayIcon.create();
    if (trayIcon == null) {
      Logs().w('Unable to create tray icon');
      if (!PlatformInfos.isMacOS) await windowManager.setPreventClose(false);
      return;
    }
    _trayIcon = trayIcon;
    trayIcon
      ..icon = tray.ImageAsset.fromAsset(
        PlatformInfos.isMacOS
            ? 'assets/logo/mini/logo_mono_mini.png'
            : 'assets/logo/mini/logo_mini.png',
      )
      // Lets macOS tint the white icon for light and dark menu bars.
      ..isIconTemplate = PlatformInfos.isMacOS
      // Linux panels open the exported menu themselves and do not report clicks.
      // https://pub.dev/packages/tray_manager
      ..setContextMenuTrigger(
        PlatformInfos.isMacOS || PlatformInfos.isLinux
            ? tray.ContextMenuTrigger.clicked
            : tray.ContextMenuTrigger.rightClicked,
      )
      ..addListener((event) {
        if (event is tray.TrayIconClickedEvent && !PlatformInfos.isMacOS) {
          _showWindow();
        }
      });
    if (!trayIcon.setVisible(true)) {
      Logs().w('Unable to show tray icon');
      _removeTrayIcon();
      if (!PlatformInfos.isMacOS) await windowManager.setPreventClose(false);
      await _showWindow();
      return;
    }
    _subscribeSync();
    await _setMenu(trayIcon);
  }

  void _subscribeSync() {
    for (final subscription in _syncSubscriptions) {
      subscription.cancel();
    }
    _syncSubscriptions
      ..clear()
      ..addAll(
        Matrix.of(context).widget.clients.map(
          (client) => client.onSync.stream.listen((_) => _scheduleRefresh()),
        ),
      );
  }

  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 400), () {
      final trayIcon = _trayIcon;
      if (trayIcon == null || !mounted) return;
      _setMenu(trayIcon);
    });
  }

  int _unreadCount(Client client) =>
      client.rooms.where((room) => room.isUnreadOrInvited).length;

  String _tooltip(int unreadCount) {
    final name = AppSettings.applicationName.value;
    if (unreadCount == 0) return name;
    return '$name ($unreadCount)';
  }

  Future<void> _setMenu(tray.TrayIcon trayIcon) async {
    final l10n = L10n.of(context);
    final client = Matrix.of(context).client;
    final lockActive = AppLock.of(context).isActive;
    final unreadCount = lockActive ? 0 : _unreadCount(client);
    // Do not leak chat names next to a locked app.
    final rooms = lockActive
        ? <Room>[]
        : client.rooms
              .where(
                (room) =>
                    room.membership == Membership.join &&
                    !room.isSpace &&
                    room.pushRuleState == PushRuleState.notify,
              )
              .take(10)
              .toList();
    final signature = [
      client.clientName,
      lockActive,
      unreadCount,
      l10n.localeName,
      ...rooms.map(
        (room) =>
            '${room.id}:${room.notificationCount}:${room.getLocalizedDisplayname()}',
      ),
    ].join('|');
    trayIcon
      ..setTooltip(_tooltip(unreadCount))
      ..setTitle(unreadCount == 0 ? null : unreadCount.toString());
    if (signature == _menuSignature) return;
    _menuSignature = signature;

    final menu = tray.Menu.create()!;
    final handles = <Object>[menu];
    void addItem(String label, VoidCallback onClick) {
      final item = tray.MenuItem.createWithLabelAndType(
        label,
        tray.MenuItemType.normal,
      )!;
      item.addListener((event) {
        if (event is tray.MenuItemClickedEvent) onClick();
      });
      menu.addItem(item);
      handles.add(item);
    }

    for (final room in rooms) {
      await room.loadHeroUsers();
      if (!mounted || _trayIcon != trayIcon) return;
      final name = room.getLocalizedDisplayname(MatrixLocals(l10n));
      addItem(
        room.notificationCount > 0 ? '$name (${room.notificationCount})' : name,
        () {
          _showWindow();
          FluffyChatApp.router.go('/rooms/${room.id}');
        },
      );
    }
    if (rooms.isNotEmpty) menu.addSeparator();
    addItem(l10n.open, _showWindow);
    addItem(l10n.quit, windowManager.destroy);

    trayIcon.setContextMenu(menu);
    _menuHandles = handles;
  }

  Future<void> _showWindow() async {
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onWindowClose() {
    if (_trayIcon != null || PlatformInfos.isMacOS) windowManager.hide();
  }

  @override
  Widget build(BuildContext context) {
    if (PlatformInfos.isDesktop &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      Provider.of<MatrixState>(context);
      Provider.of<AppLock>(context);
    }
    return widget.child;
  }
}

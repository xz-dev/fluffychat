// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:matrix/matrix.dart';

abstract class DesktopAutostart {
  static LaunchAtLogin? _login;

  static bool get isSupported =>
      PlatformInfos.isDesktop && LaunchAtLogin.isSupported();

  static LaunchAtLogin? get _instance {
    if (!isSupported) return null;
    return _login ??= LaunchAtLogin.createWithIdAndDisplayName(
      AppConfig.appId,
      AppSettings.applicationName.value,
    );
  }

  static bool get isEnabled => _instance?.isEnabled ?? false;

  static Future<void> setEnabled(bool enabled) async {
    final login = _instance;
    if (login == null) return;
    if (!enabled) {
      if (!login.disable()) {
        Logs().w('Unable to disable launch at startup');
      }
      return;
    }
    // macOS SMAppService starts the app bundle and never delivers arguments.
    if (!PlatformInfos.isMacOS) {
      login.setProgram(
        Platform.resolvedExecutable,
        AppSettings.startHidden.value ? const ['--hidden'] : const [],
      );
    }
    if (!login.enable()) {
      Logs().w('Unable to enable launch at startup');
    }
  }
}

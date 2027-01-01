// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

abstract class DesktopAutostart {
  static bool get isSupported => false;

  static bool get isEnabled => false;

  static Future<void> setEnabled(bool enabled) => Future.value();
}

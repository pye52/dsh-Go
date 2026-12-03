import 'dart:convert';

import '../protocol/wire.dart';

final _bindingId = RegExp(r'^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$');

class AccountDeletionOptions {
  AccountDeletionOptions.fromJson(Json json)
    : requiresPassword = field<bool>(json, 'requiresPassword'),
      providers = List.unmodifiable((json['providers'] as List? ?? const []).cast<String>()),
      supportEmail = field<String?>(json, 'supportEmail');

  final bool requiresPassword;
  final List<String> providers;
  final String? supportEmail;
}

typedef AccountDeletionOAuthProof = ({String attemptId, String verifier});

class Computer {
  const Computer({required this.id, required this.name, required this.platform, required this.key});

  final String id;
  final String name;
  final String platform;
  final String key;

  @override
  bool operator ==(Object other) => other is Computer && other.id == id && other.key == key;

  @override
  int get hashCode => Object.hash(id, key);
}

class PairInvite {
  const PairInvite._(this.id, this.desktopKey, this.secret);

  factory PairInvite.parse(String raw, Uri accountOrigin) {
    if (raw.length > 2048) throw const FormatException('无效的 WebCross 配对链接');
    final uri = Uri.parse(raw.trim());
    if (uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.origin != accountOrigin.origin ||
        uri.path != '/pocket/pair' ||
        uri.hasQuery ||
        uri.userInfo.isNotEmpty ||
        !uri.hasFragment) {
      throw const FormatException('无效的 WebCross 配对链接');
    }
    final json = decode(utf8.decode(decodeKey(uri.fragment)));
    final id = string(json, 'id');
    final key = string(json, 'desktopKey');
    final secret = string(json, 'secret');
    if (json['type'] != 'webcross-pocket-v1' || !_bindingId.hasMatch(id) || !_isKey(key) || !_isKey(secret)) {
      throw const FormatException('无效的 WebCross 配对链接');
    }
    return PairInvite._(id, key, secret);
  }

  final String id;
  final String desktopKey;
  final String secret;
}

bool _isKey(String value) {
  if (value.length != 43) return false;
  final bytes = decodeKey(value);
  return bytes.length == 32 && encodeKey(bytes) == value;
}

class PairClaim {
  const PairClaim(this.id, this.expiresAt);

  final String id;
  final DateTime expiresAt;
}

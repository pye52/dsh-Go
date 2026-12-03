import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../../secrets/secure_storage.dart';
import 'account_models.dart';
import '../protocol/wire.dart';

const _pocket = '/api/v1/pocket';

class WebCrossAccountRepository {
  WebCrossAccountRepository({
    required this.origin,
    Uri? signalOrigin,
    required this.os,
    required this.language,
    required this._storage,
    required this._client,
    String? storageNamespace,
  }) : signalOrigin = signalOrigin ?? origin,
       _storageNamespace = storageNamespace ?? origin.authority;

  final Uri origin;
  final Uri signalOrigin;
  final String os;
  final String Function() language;
  final AppSecureStorage _storage;
  final http.Client _client;
  final String _storageNamespace;
  final _ed25519 = Ed25519();
  late final String _installation;
  late final SimpleKeyPair _keys;
  late final String _phoneKey;
  String? _refreshToken;
  String? _accessToken;
  DateTime? _expires;
  Future<void>? _refreshing;
  String? accountId;

  String _key(String name) => 'webcross.$_storageNamespace.$name';
  String _accountKey(String name) => _key('account.$accountId.$name');

  bool get signedIn => _refreshToken != null;

  Future<void> initialize() async {
    final installation = await _storage.read(key: _key('installation')) ?? newWireId();
    await _storage.write(key: _key('installation'), value: installation);
    final storedSeed = await _storage.read(key: _key('ed25519'));
    final seed = storedSeed == null ? randomBytes(32) : decodeKey(storedSeed);
    if (storedSeed == null) await _storage.write(key: _key('ed25519'), value: encodeKey(seed));
    final keys = await _ed25519.newKeyPairFromSeed(seed);
    final phoneKey = encodeKey((await keys.extractPublicKey()).bytes);
    final refresh = await _storage.read(key: _key('refresh'));

    _installation = installation;
    _keys = keys;
    _phoneKey = phoneKey;
    _refreshToken = refresh;
  }

  Json get _phone => {'installationId': _installation, 'name': os == 'ios' ? 'iPhone' : 'Android', 'platform': os};

  String get _region => Platform.localeName.endsWith('_CN') ? 'china' : 'international';

  Future<List<String>> providers() async {
    final response = await _request('GET', '/api/v1/auth/providers', query: {'region': _region});
    return List.unmodifiable((response['providers'] as List).cast<String>());
  }

  Future<void> login(String email, String password) async {
    await _setSession(
      await _request('POST', '$_pocket/auth/login', data: {'email': email, 'password': password, 'phone': _phone}),
    );
  }

  Future<void> oauth(String provider, Future<bool> Function(Uri) open, {required bool Function() active}) async {
    final (verifier, challenge) = await _newOAuthChallenge();
    final attempt = await _request(
      'POST',
      '/api/v1/oauth/start',
      data: {'provider': provider, 'codeChallenge': challenge, 'region': _region},
    );
    if (!active()) return;
    await _openOAuth(attempt, open);
    final result = await _waitForOAuth(
      active,
      () => _request(
        'POST',
        '$_pocket/auth/oauth/complete',
        data: {'attemptId': string(attempt, 'attemptId'), 'verifier': verifier, 'phone': _phone},
      ),
    );
    if (result == null) return;
    if (string(result, 'status') != 'authenticated') throw const RemoteError('oauth-invalid');
    await _setSession(object(result['session']));
  }

  Future<AccountDeletionOptions> deletionOptions() async => AccountDeletionOptions.fromJson(
    await _request('GET', '$_pocket/account/deletion', authorization: await authorization()),
  );

  Future<AccountDeletionOAuthProof?> verifyDeletionOAuth(
    String provider,
    Future<bool> Function(Uri) open, {
    required bool Function() active,
  }) async {
    final (verifier, challenge) = await _newOAuthChallenge();
    final attempt = await _request(
      'POST',
      '$_pocket/account/deletion/oauth/start',
      authorization: await authorization(),
      data: {'provider': provider, 'codeChallenge': challenge},
    );
    if (!active()) return null;
    await _openOAuth(attempt, open);
    final proof = (attemptId: string(attempt, 'attemptId'), verifier: verifier);
    final result = await _waitForOAuth(
      active,
      () async => _request(
        'POST',
        '$_pocket/account/deletion/oauth/verify',
        authorization: await authorization(),
        data: _deletionOAuthJson(proof),
      ),
    );
    if (result == null) return null;
    if (string(result, 'status') != 'verified') throw const RemoteError('oauth-invalid');
    return proof;
  }

  Future<void> deleteAccount({String? password, AccountDeletionOAuthProof? oauth}) async {
    final response = await _request(
      'DELETE',
      '$_pocket/account',
      authorization: await authorization(),
      data: oauth == null ? {'password': password} : {'oauth': _deletionOAuthJson(oauth)},
    );
    if (response['deleted'] != true) throw const FormatException('Expected account deletion confirmation');
  }

  Future<void> forgetDeletedAccount() async {
    final prefix = _accountKey('');
    await _forget();
    final keys = (await _storage.readAll()).keys.where((key) => key.startsWith(prefix)).toList(growable: false);
    await Future.wait(keys.map((key) => _storage.delete(key: key)));
  }

  Json _deletionOAuthJson(AccountDeletionOAuthProof proof) => {
    'attemptId': proof.attemptId,
    'verifier': proof.verifier,
  };

  Future<(String, String)> _newOAuthChallenge() async {
    final verifier = encodeKey(randomBytes(32));
    final challenge = await Sha256().hash(utf8.encode(verifier));
    return (verifier, encodeKey(challenge.bytes));
  }

  Future<void> _openOAuth(Json attempt, Future<bool> Function(Uri) open) async {
    final url = Uri.parse(string(attempt, 'authorizationUrl'));
    if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty || !await open(url)) {
      throw const RemoteError('oauth-failed');
    }
  }

  Future<Json?> _waitForOAuth(bool Function() active, Future<Json> Function() check) async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!active()) return null;
      final result = await check();
      if (string(result, 'status') != 'pending') return result;
    }
    throw const RemoteError('oauth-expired');
  }

  Future<String> authorization() async {
    if (_expires?.isAfter(DateTime.now().add(const Duration(minutes: 1))) != true) {
      final refresh = _refreshToken;
      if (refresh == null) throw const RemoteError('login-required', 401);
      _refreshing ??= _renew(refresh).whenComplete(() => _refreshing = null);
      await _refreshing;
    }
    return 'Bearer $_accessToken';
  }

  Future<void> _renew(String refresh) async {
    try {
      await _setSession(await _request('POST', '$_pocket/auth/refresh', data: {'refreshToken': refresh}));
    } on RemoteError catch (error) {
      if (error.status == 401) await _forget();
      rethrow;
    }
  }

  Future<void> _setSession(Json response) async {
    final refresh = string(response, 'refreshToken');
    final access = string(response, 'accessToken');
    final expires = field<int>(response, 'expiresIn');
    final identity = string(object(response['account']), 'id');
    await _storage.write(key: _key('refresh'), value: refresh);
    _refreshToken = refresh;
    _accessToken = access;
    _expires = DateTime.now().add(Duration(seconds: expires));
    accountId = identity;
  }

  Future<void> logout() async {
    try {
      await _request('POST', '$_pocket/auth/logout', authorization: await authorization());
    } on RemoteError catch (error) {
      if (error.status != 401) rethrow;
    }
    await _forget();
  }

  Future<void> _forget() async {
    _accessToken = null;
    _refreshToken = null;
    _expires = null;
    accountId = null;
    await _storage.delete(key: _key('refresh'));
  }

  Future<PairClaim> claim(PairInvite invite) async {
    final auth = await authorization();
    final response = await _request(
      'POST',
      '$_pocket/pairings/${invite.id}/claim',
      authorization: auth,
      data: {
        'secret': invite.secret,
        'phoneKey': _phoneKey,
        'proof': await sign(['pocket-claim-v1', invite.id, invite.desktopKey, _phoneKey, invite.secret]),
      },
    );
    final id = string(response, 'id');
    final expiresAt = DateTime.fromMillisecondsSinceEpoch(field<int>(response, 'expiresAt'));
    if (id != invite.id) throw const FormatException('配对响应与邀请不符');
    await _storage.write(
      key: _accountKey('pending-pair'),
      value: jsonEncode({'id': id, 'desktopKey': invite.desktopKey}),
    );
    return PairClaim(id, expiresAt);
  }

  Future<List<Computer>> computers() async {
    final response = await _request('GET', '$_pocket/bindings', authorization: await authorization());
    final pendingKey = _accountKey('pending-pair');
    final stored = await _storage.read(key: pendingKey);
    final pending = stored == null ? null : decode(stored);
    final computers = <Computer>[];
    for (final row in objects(response, 'items')) {
      final id = string(row, 'id');
      final key = string(row, 'desktopKey');
      final bindingKey = _accountKey('binding.$id');
      final saved = await _storage.read(key: bindingKey);
      final scanned = pending?['id'] == id && pending?['desktopKey'] == key;
      if (saved != key && !scanned) continue;
      if (row['phoneKey'] != _phoneKey ||
          !await verify(key, string(row, 'desktopProof'), ['pocket-binding-v1', id, key, _phoneKey])) {
        continue;
      }
      if (scanned) {
        await _storage.write(key: bindingKey, value: key);
        await _storage.delete(key: pendingKey);
      }
      computers.add(Computer(id: id, key: key, name: string(row, 'name'), platform: string(row, 'platform')));
    }
    return List.unmodifiable(computers);
  }

  Future<void> removeComputer(String id) async {
    await _request('DELETE', '$_pocket/bindings/$id', authorization: await authorization());
    await _storage.delete(key: _accountKey('binding.$id'));
  }

  Future<String?> selectedComputer() => _storage.read(key: _accountKey('selected'));

  Future<void> selectComputer(String? id) => _storage.write(key: _accountKey('selected'), value: id);

  Future<String> sign(List<String> values) async {
    final signature = await _ed25519.sign(utf8.encode(jsonEncode(values)), keyPair: _keys);
    return encodeKey(signature.bytes);
  }

  Future<bool> verify(String key, String proof, List<String> values) async {
    try {
      return await _ed25519.verify(
        utf8.encode(jsonEncode(values)),
        signature: Signature(decodeKey(proof), publicKey: SimplePublicKey(decodeKey(key), type: KeyPairType.ed25519)),
      );
    } on FormatException {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  Future<Json> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Json? data,
    String? authorization,
  }) async {
    final request = http.Request(method, origin.replace(path: path, queryParameters: query))
      ..followRedirects = false
      ..headers['Accept-Language'] = language();
    if (authorization != null) request.headers['Authorization'] = authorization;
    if (data != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(data);
    }
    final response = await _client.send(request).then(http.Response.fromStream).timeout(const Duration(seconds: 15));
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.bodyBytes.isEmpty ? const {} : decode(utf8.decode(response.bodyBytes));
    }
    String code = 'request-failed';
    try {
      final error = decode(utf8.decode(response.bodyBytes));
      final details = error['details'];
      code = switch ((details is Json ? details['reason'] : null, error['code'])) {
        (final String reason, _) => reason,
        (_, final String value) => value,
        _ => code,
      };
    } on FormatException {
      // HTTP 状态仍可识别过期登录，代理的错误正文不一定是 JSON。
    }
    throw RemoteError(code, response.statusCode);
  }
}

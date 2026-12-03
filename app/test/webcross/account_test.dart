import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/webcross/account/account_models.dart';
import 'package:dsh_app/webcross/account/account_repository.dart';
import 'package:dsh_app/webcross/protocol/wire.dart';
import 'package:dsh_app/webcross/state/account_state.dart';
import 'package:dsh_app/webcross/ui/account/account_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';

const _binding = '550e8400-e29b-41d4-a716-446655440000';
const _account = 'webcross.account.webcross.ai.account.account-for-tests.';
final _pairOrigin = Uri.parse('https://account.webcross.ai');
const _prefix = '/api/v1/pocket';

String _qr(String desktopKey, String secret) =>
    'https://account.webcross.ai/pocket/pair#${encodeKey(utf8.encode(jsonEncode({'type': 'webcross-pocket-v1', 'id': _binding, 'desktopKey': desktopKey, 'secret': secret})))}';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({'dsh.account': 'separate'});
  });

  test('二维码校验要求 WebCross 的域名、路径和有效公钥', () {
    final key = encodeKey(List.filled(32, 2));
    final secret = encodeKey(List.filled(32, 3));
    final code = _qr(key, secret);
    expect(PairInvite.parse(' $code ', _pairOrigin).id, _binding);
    final cnOrigin = Uri.parse('https://account.webcrossai.cn');
    final cnCode = code.replaceFirst(_pairOrigin.origin, cnOrigin.origin);
    expect(PairInvite.parse(cnCode, cnOrigin).id, _binding);
    expect(() => PairInvite.parse(cnCode, _pairOrigin), throwsFormatException);
    expect(() => PairInvite.parse(code.replaceFirst('account.webcross.ai', 'example.org'), _pairOrigin), throwsFormatException);
    expect(() => PairInvite.parse(code.replaceFirst('/pocket/pair', '/pair'), _pairOrigin), throwsFormatException);
    expect(() => PairInvite.parse(_qr('invalid', secret), _pairOrigin), throwsFormatException);
  });

  test('账号与桌面签名验证贯通，只有通过验证的绑定会恢复', () async {
    final sign = Ed25519();
    final desktop = await sign.newKeyPair();
    final desktopKey = encodeKey((await desktop.extractPublicKey()).bytes);
    final secret = encodeKey(List.filled(32, 3));
    const storage = AppSecureStorage(FlutterSecureStorage());
    var wrongProof = true;
    String? phoneKey;
    String? installation;
    final client = MockClient((request) async {
      if (request.url.path == '$_prefix/auth/login') {
        final input = decode(request.body);
        installation = string(object(input['phone']), 'installationId');
      }
      if (request.url.path == '$_prefix/auth/login' || request.url.path == '$_prefix/auth/refresh') {
        return _json({
          'accessToken': 'test-access',
          'refreshToken': 'test-refresh',
          'expiresIn': 3600,
          'account': {'id': 'account-for-tests'},
        });
      }

      expect(request.headers['authorization'], 'Bearer test-access');
      if (request.url.path.endsWith('/claim')) {
        final body = decode(request.body);
        expect(body['secret'], secret);
        final key = phoneKey = string(body, 'phoneKey');
        final proof = string(body, 'proof');
        expect(
          await sign.verify(
            utf8.encode(jsonEncode(['pocket-claim-v1', _binding, desktopKey, key, secret])),
            signature: Signature(
              decodeKey(proof),
              publicKey: SimplePublicKey(decodeKey(key), type: KeyPairType.ed25519),
            ),
          ),
          isTrue,
        );
        return _json({
          'id': _binding,
          'expiresAt': DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch,
        });
      }
      if (request.url.path == '$_prefix/bindings') {
        final proof = await sign.sign(
          utf8.encode(jsonEncode(['pocket-binding-v1', _binding, desktopKey, wrongProof ? 'another-phone' : phoneKey])),
          keyPair: desktop,
        );
        return _json({
          'items': [
            {
              'id': _binding,
              'name': '测试电脑',
              'platform': 'macos',
              'desktopKey': desktopKey,
              'phoneKey': phoneKey,
              'desktopProof': encodeKey(proof.bytes),
            },
          ],
        });
      }
      expect(request.url.path, '$_prefix/auth/logout');
      return _json({'revoked': true});
    });

    WebCrossAccountRepository open() => WebCrossAccountRepository(
      origin: Uri.parse('https://account.webcross.ai'),
      os: 'android',
      language: () => 'zh',
      storage: storage,
      client: client,
    );
    final repo = open();
    await repo.initialize();
    await repo.login('person@example.org', 'test-password');
    expect(installation, matches(r'^[0-9a-f-]{36}$'));
    final receipt = await repo.claim(PairInvite.parse(_qr(desktopKey, secret), _pairOrigin));
    expect(receipt.id, _binding);
    expect(await repo.computers(), isEmpty);
    expect(await storage.read(key: '${_account}binding.$_binding'), isNull);
    expect((await storage.read(key: '${_account}pending-pair'))?.contains(secret), isFalse);

    wrongProof = false;
    final computer = (await repo.computers()).single;
    expect(computer.name, '测试电脑');
    expect(await storage.read(key: '${_account}pending-pair'), isNull);
    final scope = ProviderContainer(overrides: [webCrossAccountRepositoryProvider.overrideWithValue(open())]);
    addTearDown(scope.dispose);
    scope.listen(webCrossAccountProvider, (_, _) {});
    final account = scope.read(webCrossAccountProvider.notifier);
    await account.refreshComputers();
    await account.chooseComputer(computer);
    final state = scope.read(webCrossAccountProvider);
    expect(state.error, isNull);
    expect(state.selected, computer);
    expect(scope.read(activeHostProvider), HostRef.webrtc(computer.id));

    final restored = open();
    await restored.initialize();
    expect(restored.signedIn, isTrue);
    expect(await restored.computers(), [computer]);
    expect(await restored.selectedComputer(), computer.id);
    await restored.logout();
    expect(restored.signedIn, isFalse);
    expect(await storage.read(key: 'dsh.account'), 'separate');
  });

  testWidgets('注销需要两次确认，失败可重试，成功后清除当前账号的本地连接信息', (tester) async {
    const refreshKey = 'webcross.account.webcross.ai.refresh';
    const storage = AppSecureStorage(FlutterSecureStorage());
    FlutterSecureStorage.setMockInitialValues({
      'dsh.account': 'separate',
      refreshKey: 'test-refresh',
      '${_account}binding.$_binding': 'desktop-key',
      '${_account}selected': _binding,
      '${_account}pending-pair': 'pending-pair',
    });
    var optionsRequests = 0;
    final submitted = <String>[];
    final repository = WebCrossAccountRepository(
      origin: Uri.parse('https://account.webcross.ai'),
      os: 'ios',
      language: () => 'zh',
      storage: storage,
      client: MockClient((request) async {
        switch (request.url.path) {
          case '$_prefix/auth/refresh':
            return _json({
              'accessToken': 'test-access',
              'refreshToken': 'test-refresh',
              'expiresIn': 3600,
              'account': {'id': 'account-for-tests'},
            });
          case '$_prefix/account/deletion':
            optionsRequests++;
            return _json({'requiresPassword': true, 'supportEmail': null, 'providers': []});
          case '$_prefix/account':
            expect(request.method, 'DELETE');
            expect(request.headers['authorization'], 'Bearer test-access');
            submitted.add(string(decode(request.body), 'password'));
            return switch (submitted.length) {
              1 => _json({'code': 'reauthentication-required'}, 401),
              2 => throw http.ClientException('disconnected'),
              _ => _json({'deleted': true}),
            };
          default:
            fail('Unexpected request to ${request.url.path}');
        }
      }),
    );
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        overrides: [webCrossAccountRepositoryProvider.overrideWithValue(repository)],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => openWebCrossAccount(context), child: const Text('打开账号')),
          ),
        ),
      ),
    );

    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    final scope = ProviderScope.containerOf(tester.element(find.text('打开账号')));
    final host = scope.read(activeHostProvider.notifier);
    await tester.runAsync(() => host.ready);
    host.select(HostRef.webrtc(_binding));
    await tap('打开账号');
    await tap('注销账号');
    expect(find.textContaining('原账号无法恢复'), findsOneWidget);
    await tap('取消');
    expect(optionsRequests, 0);

    await tap('注销账号');
    await tap('继续注销');
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '确认注销')).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'test-password');
    await tap('取消');
    expect(optionsRequests, 1);
    expect(submitted, isEmpty);

    await tap('注销账号');
    await tap('继续注销');
    await tester.enterText(find.byType(TextField), 'wrong-password');
    await tester.pump();
    await tap('确认注销');
    expect(find.text('当前密码错误，请重试'), findsOneWidget);
    expect(scope.read(webCrossAccountProvider).signedIn, isTrue);
    expect(await storage.read(key: refreshKey), 'test-refresh');

    await tester.enterText(find.byType(TextField), 'test-password');
    await tester.pump();
    await tap('确认注销');
    expect(find.text('请求失败，请重试'), findsOneWidget);
    await tap('确认注销');
    expect(find.text('账号已注销'), findsOneWidget);
    expect(find.text('打开账号'), findsOneWidget);
    expect(scope.read(webCrossAccountProvider).signedIn, isFalse);
    expect(scope.read(activeHostProvider), isNot(HostRef.webrtc(_binding)));
    expect(submitted, ['wrong-password', 'test-password', 'test-password']);
    final remainingKeys = await storage.readAll();
    expect(remainingKeys.keys.any((key) => key.startsWith(_account)), isFalse);
    expect(remainingKeys[refreshKey], isNull);
    expect(remainingKeys['dsh.account'], 'separate');
  });

  test('第三方身份验证的证明只有在提交注销时才用于删除账号', () async {
    const storage = AppSecureStorage(FlutterSecureStorage());
    const attemptId = '72ccca8d-38cc-4f7e-8400-07afad6adbdb';
    String? challenge;
    var deleted = false;
    final repository = WebCrossAccountRepository(
      origin: Uri.parse('https://account.webcross.ai'),
      os: 'android',
      language: () => 'zh',
      storage: storage,
      client: MockClient((request) async {
        switch (request.url.path) {
          case '$_prefix/auth/login':
            return _json({
              'accessToken': 'test-access',
              'refreshToken': 'test-refresh',
              'expiresIn': 3600,
              'account': {'id': 'account-for-tests'},
            });
          case '$_prefix/account/deletion/oauth/start':
            final body = decode(request.body);
            expect(body['provider'], 'github');
            challenge = string(body, 'codeChallenge');
            return _json({'attemptId': attemptId, 'authorizationUrl': 'https://github.com/login/oauth/authorize'});
          case '$_prefix/account/deletion/oauth/verify':
            final body = decode(request.body);
            final hash = await Sha256().hash(utf8.encode(string(body, 'verifier')));
            expect(encodeKey(hash.bytes), challenge);
            expect(body['attemptId'], attemptId);
            return _json({'status': 'verified'});
          case '$_prefix/account':
            expect(request.method, 'DELETE');
            expect(object(decode(request.body)['oauth'])['attemptId'], attemptId);
            deleted = true;
            return _json({'deleted': true});
          default:
            fail('Unexpected request to ${request.url.path}');
        }
      }),
    );
    await repository.initialize();
    await repository.login('person@example.org', 'test-password');
    final proof = await repository.verifyDeletionOAuth('github', (url) async {
      expect(url.host, 'github.com');
      return true;
    }, active: () => true);
    expect(proof, isNotNull);
    expect(deleted, isFalse);
    await repository.deleteAccount(oauth: proof!);
    expect(deleted, isTrue);
  });
}

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:http/http.dart' as http;

import '../../l10n/l10n.dart';
import '../../secrets/secure_storage.dart';
import '../../state/android_features.dart';
import '../../state/hosts_state.dart';
import '../account/account_models.dart';
import '../account/account_repository.dart';
import '../config/app_config.dart';
import '../protocol/wire.dart';

final webCrossAvailableProvider = Provider<bool>((ref) {
  final os = ref.watch(operatingSystemProvider);
  return os == 'android' || os == 'ios';
});

final webCrossAccountRepositoryProvider = Provider<WebCrossAccountRepository>((ref) {
  final config = WebCrossAppConfig.fromEnvironment();
  final client = http.Client();
  ref.onDispose(client.close);
  return WebCrossAccountRepository(
    origin: config.accountOrigin,
    signalOrigin: config.signalOrigin,
    storageNamespace: config.environment == WebCrossEnvironment.dev ? 'dev.${config.accountOrigin.origin}' : null,
    os: ref.watch(operatingSystemProvider),
    language: () => appL10n.localeName.startsWith('zh') ? 'zh' : 'en',
    storage: const AppSecureStorage(),
    client: client,
  );
});

const _unspecified = Object();

class WebCrossAccountState {
  const WebCrossAccountState({
    this.ready = false,
    this.signedIn = false,
    this.busy = false,
    this.computersLoaded = false,
    this.computers = const [],
    this.providers = const [],
    this.selected,
    this.error,
  });

  final bool ready;
  final bool signedIn;
  final bool busy;
  final bool computersLoaded;
  final List<Computer> computers;
  final List<String> providers;
  final Computer? selected;
  final String? error;

  WebCrossAccountState copyWith({
    bool? ready,
    bool? signedIn,
    bool? busy,
    bool? computersLoaded,
    List<Computer>? computers,
    List<String>? providers,
    Object? selected = _unspecified,
    Object? error = _unspecified,
  }) => WebCrossAccountState(
    ready: ready ?? this.ready,
    signedIn: signedIn ?? this.signedIn,
    busy: busy ?? this.busy,
    computersLoaded: computersLoaded ?? this.computersLoaded,
    computers: computers ?? this.computers,
    providers: providers ?? this.providers,
    selected: selected == _unspecified ? this.selected : selected as Computer?,
    error: error == _unspecified ? this.error : error as String?,
  );
}

final webCrossAccountProvider = NotifierProvider<WebCrossAccountController, WebCrossAccountState>(
  WebCrossAccountController.new,
);

class WebCrossAccountController extends Notifier<WebCrossAccountState> {
  Future<void>? _initializing;
  WebCrossAccountRepository get _account => ref.read(webCrossAccountRepositoryProvider);

  @override
  WebCrossAccountState build() {
    unawaited(Future<void>.microtask(initialize));
    return const WebCrossAccountState();
  }

  Future<void> initialize() async {
    if (state.ready) return;
    _initializing ??= _restore().whenComplete(() => _initializing = null);
    await _initializing;
  }

  Future<void> _restore() async {
    try {
      await _account.initialize();
      if (ref.mounted) state = state.copyWith(ready: true, signedIn: _account.signedIn, error: null);
    } catch (error) {
      if (!ref.mounted) return;
      final invalidConfig = error is ProviderException && error.exception is WebCrossConfigException;
      state = state.copyWith(error: invalidConfig ? 'config-invalid' : 'request-failed');
    }
  }

  Future<void> loadProviders() => _run(() async {
    state = state.copyWith(providers: await _account.providers());
  });

  Future<void> login(String email, String password) => _run(() => _account.login(email.trim(), password));

  Future<void> oauth(String provider, Future<bool> Function(Uri) open, bool Function() active) =>
      _run(() => _account.oauth(provider, open, active: active));

  Future<void> logout() => _run(() async {
    await _account.logout();
    await _clearSignedOutState();
  });

  Future<AccountDeletionOptions?> deletionOptions() async {
    AccountDeletionOptions? options;
    await _run(() async => options = await _account.deletionOptions());
    return options;
  }

  Future<AccountDeletionOAuthProof?> verifyDeletionOAuth(
    String provider,
    Future<bool> Function(Uri) open,
    bool Function() active, {
    required void Function(String) onError,
  }) async {
    AccountDeletionOAuthProof? proof;
    await _run(
      () async => proof = await _account.verifyDeletionOAuth(provider, open, active: active),
      onError: onError,
    );
    return proof;
  }

  Future<bool> deleteAccount({
    String? password,
    AccountDeletionOAuthProof? oauth,
    required void Function(String) onError,
  }) async {
    var deleted = false;
    await _run(() async {
      await _account.deleteAccount(password: password, oauth: oauth);
      deleted = true;
      try {
        await _account.forgetDeletedAccount();
      } finally {
        await _clearSignedOutState();
      }
    }, onError: onError);
    return deleted;
  }

  Future<void> _clearSignedOutState() async {
    await ref.read(activeHostProvider.notifier).forget((host) => host.kind == HostKind.webrtc);
    state = const WebCrossAccountState(ready: true, busy: true);
  }

  Future<void> refreshComputers() => _run(() async {
    final computers = await _account.computers();
    final id = state.selected?.id ?? await _account.selectedComputer();
    final selected = computers.where((computer) => computer.id == id).firstOrNull;
    state = state.copyWith(computers: computers, selected: selected, computersLoaded: true);
    await ref
        .read(activeHostProvider.notifier)
        .forget((host) => host.kind == HostKind.webrtc && !computers.any((computer) => computer.id == host.id));
  });

  Future<void> chooseComputer(Computer computer) => _run(() async {
    await _account.selectComputer(computer.id);
    state = state.copyWith(selected: computer);
    ref.read(activeHostProvider.notifier).select(HostRef.webrtc(computer.id, name: computer.name));
  });

  Future<void> removeComputer(Computer computer) => _run(() async {
    await _account.removeComputer(computer.id);
    await ref
        .read(activeHostProvider.notifier)
        .forget((host) => host.kind == HostKind.webrtc && host.id == computer.id);
    final selected = state.selected;
    if (selected?.id == computer.id) await _account.selectComputer(null);
    state = state.copyWith(
      computers: state.computers.where((item) => item.id != computer.id).toList(growable: false),
      selected: selected?.id == computer.id ? null : selected,
    );
  });

  Future<PairClaim?> claim(PairInvite invite) async {
    PairClaim? receipt;
    await _run(() async => receipt = await _account.claim(invite));
    return receipt;
  }

  Future<void> _run(Future<void> Function() work, {void Function(String)? onError}) async {
    await initialize();
    if (!ref.mounted || !state.ready || state.busy) return;
    state = state.copyWith(busy: true, error: null);
    try {
      await work();
      if (ref.mounted) state = state.copyWith(signedIn: _account.signedIn);
    } catch (error) {
      if (!ref.mounted) return;
      final code = error is RemoteError ? error.code : 'request-failed';
      final notice = onError == null ? code : null;
      state = _account.signedIn
          ? state.copyWith(signedIn: true, error: notice)
          : WebCrossAccountState(ready: true, providers: state.providers, error: notice);
      onError?.call(code);
    } finally {
      if (ref.mounted) state = state.copyWith(busy: false);
    }
  }
}

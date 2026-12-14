import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:grpc/grpc.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_desktop.dart';
import 'package:hiddify/hiddifycore/core_interface/grpc_client_identity.dart';
import 'package:hiddify/hiddifycore/core_interface/mtls_channel_cred.dart';
import 'package:hiddify/hiddifycore/core_interface/ohos_vpn_start.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcommon/common.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore_service.pbgrpc.dart';
import 'package:hiddify/hiddifycore/generated/v2/hello/hello.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hello/hello_service.pbgrpc.dart';
import 'package:hiddify/singbox/model/core_status.dart';
import 'package:hiddify/singbox/model/singbox_config_option.dart';
import 'package:rxdart/rxdart.dart';

/// The foreground core validates profiles only. The background core runs in the
/// VPN extension process, and receives its TUN descriptor from HarmonyOS.
class CoreInterfaceOhos extends CoreInterfaceDesktop {
  static const _platform = MethodChannel('com.hiddify.app/platform');
  static const _deadline = Duration(seconds: 90);
  static final _rpcDeadline = CallOptions(timeout: const Duration(seconds: 8));
  final _status = BehaviorSubject<CoreStatus>.seeded(const CoreStatus.stopped());
  SingboxConfigOption? _options;
  ClientChannel? _vpnChannel;
  StreamSubscription<CoreInfoResponse>? _vpnStatus;
  File? _sessionStatus;
  int _generation = 0;
  bool _starting = false;
  bool _extensionRequested = false;

  @override
  bool get managesLifecycle => true;

  @override
  Stream<CoreStatus> get managedStatus => _status.stream;

  @override
  Future<String> setup(Directories directories, bool debug, int mode) async {
    try {
      return await setupLocalLibrary(directories, debug, mode);
      // Dart FFI reports a dynamic library load failure as ArgumentError.
      // ignore: avoid_catching_errors
    } on ArgumentError catch (error) {
      return 'The HarmonyOS native core could not be loaded: $error';
    }
  }

  @override
  Future<void> setOptions(SingboxConfigOption options) async {
    await _sendSettings(fgClient, options.toJson());
    _options = options;
  }

  Future<void> _sendSettings(CoreClient target, Map<String, dynamic> map) async {
    final result = await target.changeHiddifySettings(
      ChangeHiddifySettingsRequest(hiddifySettingsJson: jsonEncode(map)),
      options: _rpcDeadline,
    );
    if (result.messageType != MessageType.EMPTY) {
      throw StateError('${result.messageType}: ${result.message}');
    }
  }

  @override
  Future<bool> isBgClientAvailable() async => _vpnChannel != null;

  @override
  Future<bool> isActiveFg() async => isInitialized();

  @override
  Future<bool> isActiveBg() async => _vpnChannel != null;

  @override
  Future<bool?> reloadManaged(String path, String name, bool disableMemoryLimit) async => false;

  @override
  Future<void> startManaged(String path, String name, bool disableMemoryLimit) async {
    if (_starting) throw StateError('A HarmonyOS VPN request is still in progress.');
    _starting = true;
    try {
      if (_extensionRequested) await stop();
      final generation = ++_generation;
      _status.add(const CoreStatus.starting());
      await _start(path, name, disableMemoryLimit, generation);
    } finally {
      _starting = false;
    }
  }

  Future<void> _start(String path, String name, bool disableMemoryLimit, int generation) async {
    try {
      final options = _options ?? (throw StateError('VPN settings are not available.'));
      final controlPath = await _platform.invokeMethod<String>('vpn_control_dir');
      if (controlPath == null || controlPath.isEmpty) throw StateError('VPN control directory is not available.');
      final control = await Directory(controlPath).create(recursive: true);
      final random = Random.secure();
      final session = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      final status = File('${control.path}/$session.json');
      // Pick an ephemeral loopback port, then authenticate both endpoints. A
      // process that binds the port in the gap cannot impersonate either one.
      final reservation = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final vpnPort = reservation.port;
      await reservation.close();
      final clientIdentity = await Isolate.run(GrpcClientIdentity.generate);
      _requireCurrent(generation);
      _sessionStatus = status;
      _extensionRequested = true;
      // Consent starts the extension. Its authenticated readiness can arrive
      // before the NetworkKit start promise resolves, so monitor both at once.
      final ready = _waitForCertificate(status, generation);
      final launch = _platform
          .invokeMethod<void>('vpn_start', {
            'session': session,
            'port': vpnPort,
            'client': clientIdentity.certificatePem,
          })
          .then((_) async {
            if (generation != _generation && !_extensionRequested) {
              await _platform
                  .invokeMethod<void>('vpn_stop')
                  .timeout(const Duration(seconds: 8))
                  .catchError((Object _) {});
            }
          });
      final String serverPem;
      try {
        serverPem = await waitForOhosVpnStart(ready: ready, launch: launch);
      } on PlatformException {
        if (generation == _generation) _extensionRequested = false;
        rethrow;
      }
      _requireCurrent(generation);
      final channel = ClientChannel(
        '127.0.0.1',
        port: vpnPort,
        options: ChannelOptions(
          credentials: MTLSChannelCredentials.fromPem(
            serverCertificatePem: utf8.encode(serverPem),
            clientCertificatePem: clientIdentity.certificatePem,
            clientPrivateKeyPem: clientIdentity.privateKeyPem,
          ),
        ),
      );
      _vpnChannel = channel;
      final client = CoreClient(channel);
      await HelloClient(channel).sayHello(HelloRequest(name: 'Hiddify'), options: _rpcDeadline);
      _requireCurrent(generation);
      await _sendSettings(client, {
        ...options.toJson(),
        'enable-tun': true,
        'enable-tun-service': false,
        'auto-redirect': false,
        'router-mode': false,
        'set-system-proxy': false,
        'delegate-system-proxy': false,
        'enable-tproxy-port': false,
        'enable-redirect-port': false,
        'allow-connection-from-lan': false,
        'mtu': options.mtu <= 0 ? 1500 : options.mtu.clamp(1280, 1500),
      });
      _requireCurrent(generation);
      bgClient = client;
      final outcome = await startAndConfirm(
        client,
        StartRequest(configPath: path, configName: name, disableMemoryLimit: disableMemoryLimit),
        timeout: const Duration(seconds: 50),
      );
      _requireCurrent(generation);
      if (outcome.messageType != MessageType.EMPTY ||
          !(outcome.coreState == CoreStates.STARTED ||
              outcome.coreState == CoreStates.WAITING ||
              outcome.coreState == CoreStates.NO_AVAILABLE_PROXIES)) {
        final detail = await _platformError(status);
        throw StateError(detail ?? (outcome.message.isNotEmpty ? outcome.message : 'The VPN core did not start.'));
      }
      _requireCurrent(generation);
      final tunDeadline = Stopwatch()..start();
      while ((await _readStatus(status))?['state'] != 'tun') {
        _requireCurrent(generation);
        final failure = await _platformError(status);
        if (failure != null) throw StateError(failure);
        if (tunDeadline.elapsed > const Duration(seconds: 3)) {
          throw StateError('The system did not confirm the VPN interface.');
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      _requireCurrent(generation);
      // Tell the app that the extension and the core are both up. The existing
      // app watcher then publishes the real gRPC state, including Waiting.
      _status.add(const CoreStatus.started());
      _vpnStatus = client
          .coreInfoListener(Empty())
          .listen(
            (event) {
              if (event.coreState == CoreStates.STOPPED) _lost(generation);
            },
            onError: (Object _, StackTrace _) => _lost(generation),
            onDone: () => _lost(generation),
            cancelOnError: true,
          );
    } catch (_) {
      if (generation == _generation) {
        await stop().catchError((Object _) => false);
        rethrow;
      }
      // Stop won while the OS permission dialog was open. This start cannot
      // publish an active state or attach a channel after cancellation.
    }
  }

  void _lost(int generation) {
    if (generation != _generation || !_extensionRequested) return;
    unawaited(stop().catchError((Object _) => false));
  }

  Future<String> _waitForCertificate(File file, int generation) async {
    final clock = Stopwatch()..start();
    Duration? coreStart;
    while (clock.elapsed < _deadline) {
      _requireCurrent(generation);
      final status = await _readStatus(file);
      final certificate = status?['certificate'];
      if (status?['state'] == 'ready' && certificate is String) return certificate;
      if (status?['state'] == 'error') throw StateError((status?['message'] as String?) ?? 'VPN extension failed.');
      if (status?['state'] == 'stopped') throw StateError('The VPN extension stopped before it was ready.');
      if (status?['state'] == 'core-start') {
        coreStart ??= clock.elapsed;
        if (clock.elapsed - coreStart >= const Duration(seconds: 12)) {
          throw TimeoutException('VPN permission was granted, but the native VPN core did not finish starting.');
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw TimeoutException('The VPN extension did not become ready. Check the system VPN authorization.');
  }

  Future<String?> _platformError(File file) async {
    final status = await _readStatus(file);
    return status?['state'] == 'error' ? (status?['message'] as String?) : null;
  }

  Future<Map<String, dynamic>?> _readStatus(File file) async {
    try {
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  void _requireCurrent(int generation) {
    if (generation != _generation) throw StateError('VPN request cancelled.');
  }

  @override
  Future<bool> stop() async {
    _generation++;
    await _vpnStatus?.cancel();
    _vpnStatus = null;
    try {
      if (_extensionRequested) {
        await _platform.invokeMethod<void>('vpn_stop').timeout(const Duration(seconds: 8));
        _extensionRequested = false;
      }
    } finally {
      final channel = _vpnChannel;
      _vpnChannel = null;
      if (isInitialized()) bgClient = fgClient;
      if (channel != null) unawaited(channel.terminate());
      final file = _sessionStatus;
      _sessionStatus = null;
      if (file != null) unawaited(file.delete().then<void>((_) {}, onError: (Object _) {}));
      if (!_status.isClosed) _status.add(const CoreStatus.stopped());
    }
    return true;
  }

  @override
  Future<void> dispose() async {
    await stop().catchError((Object _) => false);
    await _status.close();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

bool lanAddress(InternetAddress ip) {
  if (ip.type != InternetAddressType.IPv4) return false;
  final b = ip.rawAddress;
  return b[0] == 10 ||
      b[0] == 192 && b[1] == 168 ||
      b[0] == 172 && b[1] >= 16 && b[1] <= 31;
}

Future<List<InternetAddress>> lanAddresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  return interfaces
      .expand((i) => i.addresses)
      .where(lanAddress)
      .toSet()
      .toList();
}

const _legacyMax = 512 * 1024;
const _max = 16 * 1024 * 1024;
const _maxDecompressed = 24 * 1024 * 1024;
final _cipher = Chacha20.poly1305Aead();
final _random = Random.secure();
List<int> _bytes(int n) => List.generate(n, (_) => _random.nextInt(256));
String _code(List<int> challenge) =>
    (ByteData.sublistView(Uint8List.fromList(challenge)).getUint32(0) % 1000000)
        .toString()
        .padLeft(6, '0');

// QR carries a fresh key. The short number shown on both devices is for
// visual confirmation only, never an encryption key or a bearer credential.
class Invitation {
  Invitation._(this.address, this.port, this._key);
  final InternetAddress address;
  final int port;
  final List<int> _key;
  String get text => 'MN1:${address.address}:$port:${base64Url.encode(_key)}';
  factory Invitation.parse(String text) {
    final parts = text.trim().split(':');
    if (parts.length != 4 || parts.first != 'MN1') {
      throw const FormatException('配对码格式不正确');
    }
    final address = InternetAddress.tryParse(parts[1]);
    final port = int.tryParse(parts[2]);
    if (address == null ||
        !lanAddress(address) ||
        port == null ||
        port < 1024 ||
        port > 65535 ||
        parts[3].length != 44) {
      throw const FormatException('请使用同一局域网内的配对码');
    }
    final key = base64Url.decode(parts[3]);
    if (key.length != 32) throw const FormatException('配对码无效');
    return Invitation._(address, port, key);
  }

  Future<void> _send(Socket socket, List<int> bytes, String label) async {
    final box = await _cipher.encrypt(
      bytes,
      secretKey: SecretKey(_key),
      aad: utf8.encode(label),
    );
    final packet = box.concatenation();
    socket.add((ByteData(4)..setUint32(0, packet.length)).buffer.asUint8List());
    socket.add(packet);
    await socket.flush().timeout(const Duration(seconds: 30));
  }

  Future<List<int>> _receive(Socket socket, int limit, String label) async {
    final buf = BytesBuilder(copy: false);
    int? size;
    await for (final part in socket) {
      buf.add(part);
      if (size == null && buf.length >= 4) {
        final bytes = buf.takeBytes();
        size = ByteData.sublistView(bytes).getUint32(0);
        if (size > limit + 28 || size < 28) throw const FormatException();
        buf.add(Uint8List.sublistView(bytes, 4));
      }
      if (size != null && buf.length >= size) {
        if (buf.length != size) throw const FormatException();
        final box = SecretBox.fromConcatenation(
          buf.takeBytes(),
          nonceLength: 12,
          macLength: 16,
        );
        return _cipher.decrypt(
          box,
          secretKey: SecretKey(_key),
          aad: utf8.encode(label),
        );
      }
    }
    throw const SocketException('对方已断开');
  }

  Future<String> receive(
    void Function(String) showCode, {
    void Function(Socket)? connected,
  }) async {
    final socket = await Socket.connect(
      address,
      port,
      timeout: const Duration(seconds: 8),
    );
    try {
      connected?.call(socket);
      final challenge = _bytes(24);
      showCode(_code(challenge));
      await _send(socket, challenge, 'MN1/request');
      final reply = await _receive(
        socket,
        _max,
        'MN1/response/${base64Url.encode(challenge)}',
      ).timeout(const Duration(seconds: 120));
      return utf8.decode(_maybeGunzip(reply));
    } finally {
      socket.destroy();
    }
  }
}

List<int> _maybeGunzip(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
    final decoded = gzip.decode(bytes);
    if (decoded.length > _maxDecompressed) {
      throw const FormatException('同步数据过大');
    }
    return decoded;
  }
  return bytes;
}

class LanOffer {
  LanOffer._(this._server, this.invitation);
  final ServerSocket _server;
  final Invitation invitation;
  final _sockets = <Socket>{};
  final _done = Completer<bool>();
  Future<bool> get done => _done.future;
  Timer? _timer;
  bool _busy = false;
  static Future<LanOffer> start(
    InternetAddress address,
    String payload,
    Future<bool> Function(String ip, String code) approve, {
    Duration lifetime = const Duration(minutes: 2),
    bool compress = false,
  }) async {
    if (!lanAddress(address) && !address.isLoopback) {
      throw const FormatException();
    }
    List<int> data = utf8.encode(payload);
    if (compress || data.length > _legacyMax) {
      data = gzip.encode(data);
    }
    if (data.length > _max) throw const FormatException('请减少本次同步的账号数量');
    final server = await ServerSocket.bind(address, 0);
    final invite = Invitation._(address, server.port, _bytes(32));
    final offer = LanOffer._(server, invite);
    offer._timer = Timer(lifetime, offer.stop);
    server.listen((socket) async {
      if (offer._busy ||
          offer._sockets.length >= 4 ||
          (!lanAddress(socket.remoteAddress) &&
              !(address.isLoopback && socket.remoteAddress.isLoopback))) {
        socket.destroy();
        return;
      }
      offer._sockets.add(socket);
      try {
        final challenge = await invite
            ._receive(socket, 24, 'MN1/request')
            .timeout(const Duration(seconds: 6));
        if (challenge.length != 24 || offer._busy || offer._done.isCompleted) {
          return;
        }
        offer._busy = true;
        final allowed = await approve(
          socket.remoteAddress.address,
          _code(challenge),
        ).timeout(const Duration(seconds: 70), onTimeout: () => false);
        if (!allowed || offer._done.isCompleted) {
          offer.stop();
          return;
        }
        await invite._send(
          socket,
          data,
          'MN1/response/${base64Url.encode(challenge)}',
        );
        await socket.close();
        offer.stop(true);
      } catch (_) {
        if (offer._busy && offer._sockets.length == 1) offer.stop();
      } finally {
        offer._sockets.remove(socket);
        socket.destroy();
      }
    }, onError: (_) => offer.stop());
    return offer;
  }

  void stop([bool sent = false]) {
    if (_done.isCompleted) return;
    _timer?.cancel();
    unawaited(_server.close());
    for (final s in _sockets) {
      s.destroy();
    }
    _done.complete(sent);
  }
}

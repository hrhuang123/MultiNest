import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

// Some local DNS proxies map hostnames to benchmark addresses. Only permit
// this path for fixed translation service names, still checked by TLS.
const _translationDomains = {
  'download.immersivetranslate.com',
  'config.immersivetranslate.com',
  'config.imtintl.com',
  'api.immersivetranslate.com',
  'api2.immersivetranslate.com',
  'api2.imtintl.com',
  'translate.googleapis.com',
  'translate-pa.googleapis.com',
  'edge.microsoft.com',
  'api-edge.cognitive.microsofttranslator.com',
  'api.cognitive.microsofttranslator.com',
};

bool translationProxyAddress(String host, InternetAddress ip) =>
    _translationDomains.contains(host) &&
    ip.type == InternetAddressType.IPv4 &&
    ip.rawAddress[0] == 198 &&
    (ip.rawAddress[1] == 18 || ip.rawAddress[1] == 19);

// Only public, explicitly named HTTPS endpoints. Resolve once and use the
// checked IP for the socket, retaining the original TLS host for verification.
bool publicAddress(InternetAddress ip) {
  if (ip.type != InternetAddressType.IPv4) return false;
  final b = ip.rawAddress;
  return ![0, 10, 127].contains(b[0]) &&
      b[0] < 224 &&
      !(b[0] == 100 && b[1] >= 64 && b[1] <= 127) &&
      !(b[0] == 169 && b[1] == 254) &&
      !(b[0] == 172 && b[1] >= 16 && b[1] <= 31) &&
      !(b[0] == 192 && [0, 168].contains(b[1])) &&
      !(b[0] == 198 && [18, 19].contains(b[1])) &&
      !(b[0] == 198 && b[1] == 51 && b[2] == 100) &&
      !(b[0] == 203 && b[1] == 0 && b[2] == 113);
}

Future<Map<String, dynamic>> scriptRequest(
  Uri url,
  Set<String> hosts,
  Map options, {
  int limit = 4 * 1024 * 1024,
  bool translation = false,
}) async {
  final method = (options['method'] ?? 'GET').toString().toUpperCase();
  if (url.scheme != 'https' ||
      url.port != 443 ||
      url.userInfo.isNotEmpty ||
      !hosts.contains(url.host) ||
      !['GET', 'POST'].contains(method) ||
      url.toString().length > 16000 ||
      InternetAddress.tryParse(url.host) != null) {
    throw const FormatException('请求不在已授权的 HTTPS 域名内');
  }
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..findProxy = (_) => 'DIRECT';
  client.connectionFactory = (uri, _, _) async {
    final list = await InternetAddress.lookup(
      uri.host,
      type: InternetAddressType.IPv4,
    );
    final address =
        list.where(publicAddress).firstOrNull ??
        (translation
            ? list
                  .where((ip) => translationProxyAddress(uri.host, ip))
                  .firstOrNull
            : null);
    if (address == null) throw const SocketException('无公网地址');
    // HttpClient does not wrap custom connection factories in TLS.
    final task = await Socket.startConnect(address, uri.port);
    Socket? connected;
    final secured = task.socket.then((socket) async {
      connected = socket;
      try {
        return await SecureSocket.secure(socket, host: uri.host);
      } catch (_) {
        socket.destroy();
        rethrow;
      }
    });
    return ConnectionTask.fromSocket(secured, () {
      task.cancel();
      connected?.destroy();
    });
  };
  Future<Map<String, dynamic>> send() async {
    final req = await client.openUrl(method, url);
    req.followRedirects = false;
    (options['headers'] as Map?)?.forEach((k, v) {
      if (RegExp(
        r'^(accept|accept-language|content-type|authorization|api-key|x-[\w-]+|ocp-apim-[\w-]+)$',
        caseSensitive: false,
      ).hasMatch(k)) {
        req.headers.set(k, v.toString());
      }
    });
    if (method == 'POST' && options['data'] != null) {
      req.add(utf8.encode(options['data'].toString()));
    }
    final res = await req.close();
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in res) {
      if (bytes.length + chunk.length > limit) {
        throw const FormatException('文件过大');
      }
      bytes.add(chunk);
    }
    final headers = StringBuffer();
    res.headers.forEach((name, values) {
      if (name != 'set-cookie') headers.writeln('$name: ${values.join(", ")}');
    });
    final binary =
        options['responseType'] == 'blob' ||
        options['responseType'] == 'arraybuffer';
    final body = bytes.takeBytes();
    return {
      if (binary) 'base64': base64Encode(body),
      if (binary)
        'mime': res.headers.contentType?.mimeType ?? 'application/octet-stream',
      'status': res.statusCode,
      'statusText': res.reasonPhrase,
      'responseHeaders': headers.toString(),
      'responseText': binary ? '' : utf8.decode(body, allowMalformed: true),
      'finalUrl': url.toString(),
    };
  }

  try {
    return await send().timeout(const Duration(seconds: 50));
  } finally {
    client.close(force: true);
  }
}

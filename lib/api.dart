import 'dart:typed_data';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

typedef RowData = Map<String, dynamic>;

class Problem implements Exception {
  final String message;
  final int? status;
  Problem(this.message, [this.status]);
  @override
  String toString() => message;
}

class Api {
  static const base = String.fromEnvironment('API_URL',
      defaultValue: 'http://127.0.0.1:8787');
  final http.Client client;
  Api({http.Client? client}) : client = client ?? http.Client();
  String name = '';
  String token = '';
  void Function()? expired;

  Future<dynamic> request(String path, [RowData? body]) async {
    final uri = Uri.parse('$base/$path');
    final headers = {
      if (body != null) 'Content-Type': 'application/json',
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
    final session = token;
    try {
      final response = await (body == null
          ? client.get(uri, headers: headers)
          : client.post(uri, headers: headers, body: jsonEncode(body)))
          .timeout(const Duration(seconds: 10));
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (response.statusCode == 401 && session.isNotEmpty && session == token) {
        expired?.call();
      }
      if (response.statusCode != 200) throw Problem(data['error'], response.statusCode);
      return data;
    } on Problem {
      rethrow;
    } catch (_) {
      throw Problem('Could not reach Ripple. Check the server and try again.');
    }
  }

  Future<List<RowData>> rows(String path) async =>
      (await request(path) as List).cast<RowData>();

  Future<http.Response> _transfer(http.BaseRequest request) async {
    final session = token;
    request.headers['Authorization'] = 'Bearer $session';
    try {
      final response = await client.send(request)
          .then(http.Response.fromStream).timeout(const Duration(minutes: 3));
      if (response.statusCode == 401 && session.isNotEmpty && session == token) {
        expired?.call();
      }
      if (response.statusCode != 200) {
        if (response.statusCode == 413) throw Problem('This file is too large.');
        throw Problem(jsonDecode(utf8.decode(response.bodyBytes))['error']);
      }
      return response;
    } on Problem {
      rethrow;
    } catch (_) {
      throw Problem('Transfer interrupted. Check the connection and try again.');
    }
  }

  Future<RowData> upload(String peer, Uint8List bytes, String caption, String filename) async {
    final request = http.MultipartRequest('POST', Uri.parse('$base/media?peer=$peer'))
      ..fields['body'] = caption
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
    final response = await _transfer(request);
    return jsonDecode(utf8.decode(response.bodyBytes)) as RowData;
  }

  Future<Uint8List> avatar(String name) async {
    final response = await _transfer(http.Request('GET', Uri.parse('$base/avatar?name=$name')));
    return response.bodyBytes;
  }

  Future<String> setAvatar(Uint8List bytes) async {
    final request = http.MultipartRequest('POST', Uri.parse('$base/avatar'))
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'photo.png'));
    final response = await _transfer(request);
    return jsonDecode(utf8.decode(response.bodyBytes))['avatar'] as String;
  }

  Future<Uint8List> download(int id) async {
    final response = await _transfer(http.Request('GET', Uri.parse('$base/media/$id')));
    return response.bodyBytes;
  }
}

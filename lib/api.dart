import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

typedef RowData = Map<String, dynamic>;

class Problem implements Exception {
  final String message;
  Problem(this.message);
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
      if (response.statusCode != 200) throw Problem(data['error']);
      return data;
    } on Problem {
      rethrow;
    } catch (_) {
      throw Problem('Could not reach Ripple. Check the server and try again.');
    }
  }

  Future<List<RowData>> rows(String path) async =>
      (await request(path) as List).cast<RowData>();
}

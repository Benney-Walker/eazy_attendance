import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Answers each request path with the next scripted reply for that path: a
/// `(status, body)` record, or a [DioExceptionType] to fail the request
/// without a response. Records every request so tests can check what was sent.
class ScriptedAdapter implements HttpClientAdapter {
  ScriptedAdapter(Map<String, List<Object>> replies)
      : _replies = {
          for (final entry in replies.entries)
            entry.key: List<Object>.of(entry.value),
        };

  final Map<String, List<Object>> _replies;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final queue = _replies[options.path];
    if (queue == null || queue.isEmpty) {
      throw StateError('No scripted reply left for ${options.path}');
    }

    final reply = queue.removeAt(0);
    if (reply is DioExceptionType) {
      throw DioException(requestOptions: options, type: reply);
    }

    final (status, body) = reply as (int, Object?);
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

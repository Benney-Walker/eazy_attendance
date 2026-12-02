import 'package:dio/dio.dart';
import 'package:eazy_attendance/core/network/api_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/scripted_adapter.dart';
import '../../helpers/token_storage.dart';

const _levels = '/staff/v1/load-levels';
const _refresh = '/auth/v1/refresh-token';

/// What CustomAuthenticationEntryPoint sends for an expired access token.
const _expiredAccessToken = (
  401,
  {
    'status': 401,
    'error': 'Session expired. Login again',
    'message': 'Full authentication is required to access this resource',
  },
);

void main() {
  late TokenStorage storage;
  String? expiredWith;

  ApiService apiWith(ScriptedAdapter adapter) {
    final api = ApiService(storage, httpClientAdapter: adapter);
    api.onSessionExpired = (message) => expiredWith = message;
    return api;
  }

  setUp(() {
    storage = TokenStorage(token: 'old', refreshToken: 'refresh');
    expiredWith = null;
  });

  test('renews the access token and replays the request', () async {
    final adapter = ScriptedAdapter({
      _levels: [
        _expiredAccessToken,
        (200, [
          {'levelId': 'LV1', 'levelName': 'JHS 1'},
        ]),
      ],
      _refresh: [
        (200, {'authToken': 'new'}),
      ],
    });

    final response = await apiWith(adapter).client.get<dynamic>(_levels);

    expect(response.statusCode, 200);
    expect(storage.token, 'new');
    expect(adapter.requests.last.headers['Authorization'], 'Bearer new');
    expect(expiredWith, isNull);
  });

  test('signs out with the backend message when the refresh token is refused',
      () async {
    final adapter = ScriptedAdapter({
      _levels: [_expiredAccessToken],
      _refresh: [
        (401, {
          'status': 401,
          'error': 'Unauthorized',
          'message': 'Invalid refresh token',
        }),
      ],
    });

    final response = await apiWith(adapter).client.get<dynamic>(_levels);

    expect(response.statusCode, 401);
    expect(expiredWith, 'Session expired. Login again');
  });

  test('keeps the session when the refresh cannot reach the server', () async {
    final adapter = ScriptedAdapter({
      _levels: [_expiredAccessToken],
      _refresh: [DioExceptionType.connectionError],
    });

    await expectLater(
      apiWith(adapter).client.get<dynamic>(_levels),
      throwsA(isA<DioException>().having(
          (e) => e.type, 'type', DioExceptionType.connectionError)),
    );
    expect(expiredWith, isNull);
    expect(storage.token, 'old');
  });

  test('keeps the session when the refresh endpoint fails on the server',
      () async {
    final adapter = ScriptedAdapter({
      _levels: [_expiredAccessToken],
      _refresh: [
        (500, {'message': 'Internal Server Error! Contact developer'}),
      ],
    });

    await expectLater(
      apiWith(adapter).client.get<dynamic>(_levels),
      throwsA(isA<DioException>()),
    );
    expect(expiredWith, isNull);
  });

  test('signs out when there is no refresh token', () async {
    storage.refreshToken = null;
    final adapter = ScriptedAdapter({
      _levels: [_expiredAccessToken],
    });

    final response = await apiWith(adapter).client.get<dynamic>(_levels);

    expect(response.statusCode, 401);
    expect(expiredWith, 'Session expired. Login again');
  });
}

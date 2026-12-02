import 'package:dio/dio.dart';
import 'package:eazy_attendance/core/network/api_error_parser.dart';
import 'package:eazy_attendance/core/network/api_exception.dart';
import 'package:flutter_test/flutter_test.dart';

Response<dynamic> _response(int status, Object? data) => Response<dynamic>(
      requestOptions: RequestOptions(path: '/test'),
      statusCode: status,
      data: data,
    );

void main() {
  group('messageFrom', () {
    test('reads message from the standard error body', () {
      expect(
        ApiErrorParser.messageFrom({
          'timestamp': '2026-12-02T10:00:00',
          'status': 409,
          'error': 'Conflict',
          'message': 'Attendance cannot be marked today',
          'path': '/api/student/v1/load-students-for-attendance/LV1/2026-12-02',
        }, statusCode: 409),
        'Attendance cannot be marked today',
      );
    });

    test('reads message from the older {message} body', () {
      expect(
        ApiErrorParser.messageFrom({'message': 'Class has no students yet'}),
        'Class has no students yet',
      );
    });

    test('joins every field of a validation failure', () {
      expect(
        ApiErrorParser.messageFrom({
          'status': 400,
          'error': 'Bad Request',
          'message': {
            'staffId': 'Staff ID is required',
            'password': 'Password is required',
          },
          'errors': {
            'staffId': 'Staff ID is required',
            'password': 'Password is required',
          },
        }, statusCode: 400),
        'Staff ID is required\nPassword is required',
      );
    });

    test('uses errors when message is missing', () {
      expect(
        ApiErrorParser.messageFrom({
          'errors': {'levelId': 'Class is required'},
        }),
        'Class is required',
      );
    });

    test("prefers the entry point's readable 401 text", () {
      expect(
        ApiErrorParser.messageFrom({
          'status': 401,
          'error': 'Session expired. Login again',
          'message': 'Full authentication is required to access this resource',
        }, statusCode: 401),
        'Session expired. Login again',
      );
    });

    test('keeps message for a 401 whose error is the reason phrase', () {
      expect(
        ApiErrorParser.messageFrom({
          'status': 401,
          'error': 'Unauthorized',
          'message': 'Invalid refresh token',
        }, statusCode: 401),
        'Invalid refresh token',
      );
    });

    test('accepts a short plain-text body', () {
      expect(ApiErrorParser.messageFrom('  Invalid staff Id  '),
          'Invalid staff Id');
    });

    test('decodes JSON that arrived as text', () {
      expect(
        ApiErrorParser.messageFrom('{"message":"Term not found"}'),
        'Term not found',
      );
    });

    test('ignores HTML pages, long text and empty bodies', () {
      expect(
        ApiErrorParser.messageFrom('<!DOCTYPE html><html>Bad gateway</html>'),
        isNull,
      );
      expect(ApiErrorParser.messageFrom('x' * 301), isNull);
      expect(ApiErrorParser.messageFrom(''), isNull);
      expect(ApiErrorParser.messageFrom(null), isNull);
      expect(ApiErrorParser.messageFrom({'message': '  '}), isNull);
      expect(ApiErrorParser.messageFrom({'error': 'Conflict'}), isNull);
    });
  });

  group('fromResponse', () {
    test('carries the backend message and status', () {
      final e = ApiErrorParser.fromResponse(
        _response(409, {'message': 'Institution has no class yet'}),
        fallback: 'Failed to load classes.',
      );
      expect(
        e,
        isA<ServerException>()
            .having((e) => e.message, 'message', 'Institution has no class yet')
            .having((e) => e.statusCode, 'statusCode', 409),
      );
    });

    test('falls back only when the backend sent no message', () {
      final e = ApiErrorParser.fromResponse(
        _response(500, ''),
        fallback: 'Failed to load classes.',
      );
      expect(e.message, 'Failed to load classes.');
    });

    test('maps 401 to UnauthorizedException', () {
      expect(
        ApiErrorParser.fromResponse(
          _response(401, {'message': 'Invalid ID or password'}),
          fallback: 'x',
        ),
        isA<UnauthorizedException>()
            .having((e) => e.message, 'message', 'Invalid ID or password'),
      );
      expect(
        ApiErrorParser.fromResponse(_response(401, null), fallback: 'x')
            .message,
        ApiErrorParser.sessionExpiredFallback,
      );
    });

    test('treats a gateway page as unreachable', () {
      expect(
        ApiErrorParser.fromResponse(
          _response(502, '<html>Application failed to respond</html>'),
          fallback: 'x',
        ),
        isA<NetworkException>(),
      );
    });

    test('keeps a backend message on a 503', () {
      expect(
        ApiErrorParser.fromResponse(
          _response(503, {'message': 'File storage is not configured'}),
          fallback: 'x',
        ).message,
        'File storage is not configured',
      );
    });
  });

  group('fromDioException', () {
    test('maps a missing response to NetworkException', () {
      expect(
        ApiErrorParser.fromDioException(
          DioException(
            requestOptions: RequestOptions(path: '/test'),
            type: DioExceptionType.connectionTimeout,
          ),
          fallback: 'x',
        ),
        isA<NetworkException>(),
      );
    });

    test('reads the response when one is attached', () {
      expect(
        ApiErrorParser.fromDioException(
          DioException(
            requestOptions: RequestOptions(path: '/test'),
            type: DioExceptionType.badResponse,
            response: _response(403, {
              'message': 'You do not have permission to perform this action',
            }),
          ),
          fallback: 'x',
        ).message,
        'You do not have permission to perform this action',
      );
    });
  });
}

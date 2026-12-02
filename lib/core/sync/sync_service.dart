import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart';

import '../config/api_config.dart';
import '../database/app_database.dart';
import '../database/attendance_status.dart';
import '../network/api_error_parser.dart';
import '../network/api_exception.dart';
import '../network/api_service.dart';
import '../network/connectivity_service.dart';
import 'rejected_upload.dart';

/// Outcome of a drain pass.
class SyncResult {
  const SyncResult({
    required this.attempted,
    required this.succeeded,
    required this.failed,
  });

  final int attempted;
  final int succeeded;
  final int failed;

  bool get didWork => attempted > 0;
}

/// Drains the offline attendance queue to the backend.
///
/// For each queued job it replays `POST /student/v2/mark-attendance` with the
/// EXACT contract the website uses — headers `Authorization`, `staffId`,
/// `selectedDate`, `levelId`, and a JSON body of `[{studentId, status}]` — from
/// the data stored on the job, so a submission uploads byte-identically even
/// after an app restart.
///
/// On success the job is deleted and its local attendance records are marked
/// synced. On failure the attempt count and the backend's message are recorded
/// and the job is kept so nothing is lost:
/// - the backend refused the marks (a 4xx other than 401/408/429): `rejected`,
///   not retried automatically, and shown in Settings with the backend's
///   message;
/// - otherwise (no network, expired session, server error): `pending`, or
///   `failed` after [maxAttempts].
class SyncService {
  SyncService({
    required AppDatabase db,
    required ApiService api,
    required ConnectivityService connectivity,
  })  : _db = db,
        _api = api,
        _connectivity = connectivity;

  final AppDatabase _db;
  final ApiService _api;
  final ConnectivityService _connectivity;

  /// After this many failed attempts a job is parked as `failed` and skipped by
  /// automatic passes (still retried on an explicit reconnect/resume trigger).
  static const int maxAttempts = 5;

  bool _running = false;

  /// True while a drain pass is in flight (for the UI's "Syncing…" state).
  bool get isRunning => _running;

  /// How many jobs are still waiting (pending or failed).
  Future<int> pendingCount() async => (await _db.getPendingJobs()).length;

  /// Uploads the backend refused, with its messages, oldest first.
  Future<List<RejectedUpload>> rejectedUploads() async {
    final jobs = await _db.getRejectedJobs();
    if (jobs.isEmpty) return const [];

    final classNames = {
      for (final level in await _db.getLevels()) level.levelId: level.levelName,
    };
    return jobs
        .map((job) => RejectedUpload(
              levelId: job.levelId,
              className: classNames[job.levelId] ?? job.levelId,
              date: job.date,
              message: job.lastError ?? 'Not accepted by the server.',
            ))
        .toList();
  }

  /// Queue the refused uploads again, for when the teacher asks (the reason
  /// may have been fixed on the server, e.g. the term has been added).
  Future<void> retryRejected() => _db.retryRejectedJobs();

  /// Attempt to upload all queued jobs. Safe to call repeatedly; overlapping
  /// calls are coalesced by an internal lock. Does nothing (attempted 0) when
  /// offline.
  Future<SyncResult> sync() async {
    if (_running) {
      return const SyncResult(attempted: 0, succeeded: 0, failed: 0);
    }
    _running = true;
    try {
      // Nothing is in flight while we hold the lock, so anything still marked
      // SYNCING was interrupted (app killed mid-upload). Without this it would
      // never be picked up again: getPendingJobs only returns PENDING/FAILED.
      await _db.recoverInterruptedJobs();

      if (!await _connectivity.isOnline) {
        return const SyncResult(attempted: 0, succeeded: 0, failed: 0);
      }

      final jobs = await _db.getPendingJobs();
      var succeeded = 0;
      var failed = 0;
      var attempted = 0;

      for (final job in jobs) {
        // Skip jobs already parked as failed beyond the ceiling; they wait for
        // an explicit trigger to be retried (handled by resetFailed()).
        if (SyncJobStatus.fromWire(job.status) == SyncJobStatus.failed &&
            job.attemptCount >= maxAttempts) {
          continue;
        }

        attempted++;
        final ok = await _uploadJob(job);
        if (ok) {
          succeeded++;
        } else {
          failed++;
        }
      }

      return SyncResult(
          attempted: attempted, succeeded: succeeded, failed: failed);
    } finally {
      _running = false;
    }
  }

  /// Re-arm jobs previously parked as `failed` so the next [sync] retries them
  /// (used on a fresh reconnect / app resume — a new chance to succeed).
  Future<void> resetFailed() async {
    final jobs = await _db.getPendingJobs();
    for (final job in jobs) {
      if (SyncJobStatus.fromWire(job.status) == SyncJobStatus.failed) {
        await _db.updateJob(
          job.id,
          SyncQueueCompanion(
            status: const Value('PENDING'),
            updatedAt: Value(DateTime.now()),
          ),
        );
      }
    }
  }

  Future<bool> _uploadJob(SyncQueueData job) async {
    // Mark as syncing.
    await _db.updateJob(
      job.id,
      SyncQueueCompanion(
        status: const Value('SYNCING'),
        updatedAt: Value(DateTime.now()),
      ),
    );

    try {
      final body = jsonDecode(job.payloadJson);

      final response = await _api.client.post(
        ApiConfig.markAttendance,
        data: body,
        options: Options(
          headers: {
            'selectedDate': job.date,
            'levelId': job.levelId,
          },
        ),
      );

      final status = response.statusCode ?? 0;
      if (status >= 200 && status < 300) {
        // Success: drop the job and mark its records synced — unless the class
        // was re-saved during the upload, in which case the job stays queued
        // with the newer marks (see AppDatabase.completeJob).
        await _db.completeJob(job);
        return true;
      }

      final message =
          ApiErrorParser.messageFrom(response.data, statusCode: status) ??
              'Server responded $status';

      if (_isRejection(status)) {
        // The backend refused these marks (e.g. 409 "Attendance cannot be
        // marked today"). The same payload would get the same answer, so park
        // it with the reason for the teacher to see.
        await _db.rejectJob(
          id: job.id,
          attemptCount: job.attemptCount + 1,
          error: message,
        );
        return false;
      }

      // Expired session, timeout, rate limit or server error: retry later.
      await _recordFailure(job, message);
      return false;
    } on DioException {
      await _recordFailure(job, const NetworkException().message);
      return false;
    } catch (e) {
      await _recordFailure(job, e.toString());
      return false;
    }
  }

  /// A refusal from the backend that retrying won't change. 401 means the
  /// session ended, 408 and 429 are transient.
  static bool _isRejection(int status) =>
      status >= 400 &&
      status < 500 &&
      status != 401 &&
      status != 408 &&
      status != 429;

  Future<void> _recordFailure(SyncQueueData job, String error) async {
    final attempts = job.attemptCount + 1;
    await _db.failJob(
      id: job.id,
      attemptCount: attempts,
      parked: attempts >= maxAttempts,
      error: error,
    );
  }
}

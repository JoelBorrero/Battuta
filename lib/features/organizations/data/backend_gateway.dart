/// Shared plumbing for the Supabase data sources: client access and the
/// translation of every error into a typed [Failure].
library;

import 'dart:async';
import 'dart:io';

import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/services/backend_http_client.dart';
import 'package:fpdart/fpdart.dart' show Either;
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

/// Returns the active client, or `null` when Supabase is not configured.
typedef SupabaseClientProvider = supa.SupabaseClient? Function();

/// Converts any exception thrown by the Supabase SDK into a [Failure].
Failure mapBackendError(Object error, [StackTrace? stackTrace]) {
  if (error is Failure) return error;
  if (error is supa.PostgrestException) {
    final code = BackendErrorCode.fromMessage(
      error.message,
      sqlState: error.code,
    );
    return code.failure(message: error.message, stackTrace: stackTrace);
  }
  if (error is supa.StorageException) {
    final status = int.tryParse(error.statusCode ?? '');
    final lower = error.message.toLowerCase();
    if (status == 413 || lower.contains('maximum allowed size')) {
      return BackendErrorCode.imageTooLarge.failure(
        message: error.message,
        stackTrace: stackTrace,
      );
    }
    if (status == 401 ||
        status == 403 ||
        lower.contains('row-level security') ||
        lower.contains('unauthorized')) {
      return BackendErrorCode.permissionDenied.failure(
        message: error.message,
        stackTrace: stackTrace,
      );
    }
    return ServerFailure(
      message: error.message,
      statusCode: status,
      stackTrace: stackTrace,
    );
  }
  if (error is NoConnectionException) {
    return ServerFailure(
      message: 'No connection to the server.',
      errorCode: BackendErrorCode.offline,
      timedOut: error.timedOut,
      stackTrace: stackTrace,
    );
  }
  // Without a status no server answered, whatever the text says.
  if (error is supa.AuthRetryableFetchException && error.statusCode == null) {
    return BackendErrorCode.offline.failure(
      message: 'No connection to the server.',
      stackTrace: stackTrace,
    );
  }
  if (error is supa.AuthException) {
    final code = BackendErrorCode.fromMessage(error.message);
    if (code != BackendErrorCode.unknown) {
      return code.failure(message: error.message, stackTrace: stackTrace);
    }
    final lower = error.message.toLowerCase();
    if (lower.contains('retryable') || lower.contains('failed host lookup')) {
      return BackendErrorCode.offline.failure(
        message: 'No connection to the server.',
        stackTrace: stackTrace,
      );
    }
    return ServerFailure(
      message: error.message,
      statusCode: int.tryParse(error.statusCode ?? ''),
      stackTrace: stackTrace,
    );
  }
  if (_isConnectivityError(error)) {
    return BackendErrorCode.offline.failure(
      message: 'No connection to the server.',
      stackTrace: stackTrace,
    );
  }
  return UnexpectedFailure(
    message: 'Unexpected backend error: $error',
    stackTrace: stackTrace,
    originalError: error,
  );
}

bool _isConnectivityError(Object error) =>
    error is SocketException ||
    error is TimeoutException ||
    error is http.ClientException ||
    error is WebSocketException ||
    error is HandshakeException ||
    error is supa.AuthRetryableFetchException;

extension OfflineResult<T> on Either<Failure, T> {
  /// The failure, when it is that there was no connection.
  Failure? get offlineFailure => fold(
    (failure) => failure.errorCode == BackendErrorCode.offline ? failure : null,
    (_) => null,
  );
}

/// Whether [error], from a write, says that the server did not do it: no row
/// was updated (which the caller raises as a [PermissionFailure]), or the
/// database or PostgREST rejected the request. After anything else, as a lost
/// answer or a 5xx, the write may have been done.
bool writeWasRefused(Object error) => switch (error) {
  PermissionFailure() => true,
  supa.PostgrestException(:final code?) => _refusalCode.hasMatch(code),
  _ => false,
};

/// Only the codes that surely mean a rejection: SQLSTATE classes 22 (bad
/// data), 23 (constraint), 28 (authorization), 42 (access or syntax) and P0
/// (raised by our functions), and PostgREST's request, schema and token errors.
/// Left out on purpose, as the outcome can be unknown: its connection and
/// internal errors (PGRST0*, PGRSTX*), and a dropped or closing connection
/// (08*, 40003, 57P0*). Without a code of either kind it is the HTTP status.
final _refusalCode = RegExp(r'^((22|23|28|42|P0)[0-9A-Z]{3}$|PGRST[123])');

/// Waits for the sign-in token to be renewed, when it expired, before anything
/// is sent with it.
///
/// Without a connection the SDK tries to renew for many seconds, so a probe of
/// the server runs beside the renewal and only its failure ends the wait. The
/// renewal itself goes on undisturbed, and `/token` is never asked an extra
/// time.
Future<void> ensureFreshSession(supa.SupabaseClient client) async {
  if (client.auth.currentSession?.isExpired != true) return;
  final renewal = client.auth.getSession();
  final http = backendHttpClients[client];
  if (http == null) {
    await renewal;
    return;
  }
  // Any status is an answer, so no key is needed.
  final probe = http.probe(
    Uri.parse(
      client.rest.url.replaceFirst(RegExp(r'/rest/v1$'), '/auth/v1/health'),
    ),
  )..ignore();
  final unreachable = Completer<void>();
  probe.then<void>(
    (_) {},
    onError: (Object e, StackTrace st) => unreachable.completeError(e, st),
  );
  try {
    await Future.any<void>([renewal, unreachable.future]);
  } on supa.AuthRetryableFetchException catch (e) {
    if (e.statusCode != null) rethrow;
    // The probe says whether it was lost or timed out; gotrue does not.
    await probe;
    rethrow;
  }
}

/// Base class of the Supabase data sources.
abstract class SupabaseGateway {
  SupabaseGateway(this.clientProvider);

  final SupabaseClientProvider clientProvider;

  /// The id of the signed-in user, or `null`.
  String? get currentUserId => clientProvider()?.auth.currentUser?.id;

  /// Runs [action] for calls anyone may make (no session needed). Still needs
  /// a client; maps errors like [run].
  Future<T> runPublic<T>(
    Future<T> Function(supa.SupabaseClient client) action,
  ) async {
    final client = clientProvider();
    if (client == null) {
      throw BackendErrorCode.offline.failure(
        message: 'Cloud services are not available.',
      );
    }
    try {
      await ensureFreshSession(client);
      return await action(client);
    } catch (e, st) {
      throw mapBackendError(e, st);
    }
  }

  /// Runs [action] with the client. Throws a typed [Failure] when there is no
  /// client ([BackendErrorCode.offline]), no session
  /// ([BackendErrorCode.notSignedIn]) or the call fails.
  Future<T> run<T>(
    Future<T> Function(supa.SupabaseClient client, String userId) action,
  ) async {
    final client = clientProvider();
    if (client == null) {
      throw BackendErrorCode.offline.failure(
        message: 'Cloud services are not available.',
      );
    }
    final userId = client.auth.currentUser?.id;
    if (userId == null) {
      throw BackendErrorCode.notSignedIn.failure(message: 'Sign in first.');
    }
    try {
      await ensureFreshSession(client);
      // Signed out, or another account, while waiting: send nothing.
      if (client.auth.currentUser?.id != userId) {
        throw BackendErrorCode.notSignedIn.failure(message: 'Sign in first.');
      }
      return await action(client, userId);
    } catch (e, st) {
      throw mapBackendError(e, st);
    }
  }
}

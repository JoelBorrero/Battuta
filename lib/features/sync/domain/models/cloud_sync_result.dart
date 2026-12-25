/// Battuta — Cloud Sync Result Model.
///
/// Encapsulates the outcome of a two-way synchronization run between
/// the local Drift SQLite database and Supabase.
library;

import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:equatable/equatable.dart';

class CloudSyncResult extends Equatable {
  const CloudSyncResult({
    required this.isSuccess,
    required this.isOffline,
    required this.pushedCount,
    required this.pulledCount,
    this.errorMessage,
    this.accountUnavailable = false,
    this.connection,
    required this.timestamp,
  });

  /// Successful sync run with counts of affected entities.
  factory CloudSyncResult.success({
    int pushedCount = 0,
    int pulledCount = 0,
    DateTime? timestamp,
  }) {
    return CloudSyncResult(
      isSuccess: true,
      isOffline: false,
      pushedCount: pushedCount,
      pulledCount: pulledCount,
      timestamp: timestamp ?? DateTime.now(),
    );
  }

  /// App is in Airplane Mode or offline without network connectivity.
  ///
  /// A lost connection has no [reason], so what shows it uses its own
  /// translated text.
  factory CloudSyncResult.offline({
    String? reason,
    ConnectionLoss? connection,
    DateTime? timestamp,
  }) {
    return CloudSyncResult(
      connection: connection,
      isSuccess: false,
      isOffline: true,
      pushedCount: 0,
      pulledCount: 0,
      errorMessage: reason,
      timestamp: timestamp ?? DateTime.now(),
    );
  }

  /// Sync operation failed due to a server or validation error.
  factory CloudSyncResult.failure({
    required String error,
    bool accountUnavailable = false,
    DateTime? timestamp,
  }) {
    return CloudSyncResult(
      isSuccess: false,
      isOffline: false,
      pushedCount: 0,
      pulledCount: 0,
      errorMessage: error,
      accountUnavailable: accountUnavailable,
      timestamp: timestamp ?? DateTime.now(),
    );
  }

  final bool isSuccess;
  final bool isOffline;
  final int pushedCount;
  final int pulledCount;
  final String? errorMessage;
  final DateTime timestamp;

  /// The run stopped because the server has no active account for the session.
  final bool accountUnavailable;

  /// How the connection failed; `null` when none was tried (not configured,
  /// signed out).
  final ConnectionLoss? connection;

  int get totalAffected => pushedCount + pulledCount;

  @override
  List<Object?> get props => [
    isSuccess,
    isOffline,
    pushedCount,
    pulledCount,
    errorMessage,
    accountUnavailable,
    connection,
    timestamp,
  ];
}

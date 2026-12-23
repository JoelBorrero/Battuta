/// State behind the Profile page: my membership in each organization and the
/// writes about me (instruments, leaving).
library;

import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/domain/entities/organization.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_profile_providers.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fpdart/fpdart.dart' hide Band;

/// My active membership in [organizationId] (`null` while unknown, signed out
/// or when I am no longer a member).
final myMembershipProvider = StreamProvider.autoDispose
    .family<OrganizationMember?, String>((ref, organizationId) {
      final me = ref.watch(currentAccountIdProvider);
      if (me == null) return Stream.value(null);
      return ref
          .watch(organizationRepositoryProvider)
          .watchMembers(organizationId)
          .map((members) {
            for (final member in members) {
              if (member.userId == me && member.isActive) return member;
            }
            return null;
          });
    });

/// My instruments across all my organizations, without duplicates, in the
/// order of my organizations.
final myInstrumentsProvider = Provider<List<String>>((ref) {
  final organizations = ref.watch(myOrganizationsProvider).value ?? const [];
  final instruments = <String>{};
  for (final organization in organizations) {
    final member = ref.watch(myMembershipProvider(organization.id)).value;
    if (member != null) instruments.addAll(member.instruments);
  }
  return instruments.toList(growable: false);
});

final _uploadedCountProvider = StreamProvider.autoDispose<int>(
  (ref) => ref.watch(songRepositoryProvider).watchUploadedCount(),
);

/// How many versions I own that have reached the server.
final myVersionCountProvider = Provider.autoDispose<int>(
  (ref) => ref.watch(_uploadedCountProvider).value ?? 0,
);

/// My assignments from today on, in all my organizations: the entries "My
/// services" lists for each. Disposed with the page, so their calendars are not
/// kept open.
final myUpcomingCountProvider = Provider.autoDispose<int>((ref) {
  var count = 0;
  for (final organization
      in ref.watch(myOrganizationsProvider).value ?? const <Organization>[]) {
    final me = ref.watch(myMembershipProvider(organization.id)).value;
    if (me == null) continue;
    for (final service in ref.watch(
      organizationServicesProvider(organization.id),
    )) {
      count += service.assignments.where((a) => a.memberId == me.id).length;
    }
  }
  return count;
});

/// The writes the Profile page makes about me.
class ProfileActions {
  const ProfileActions(this._ref);

  final Ref _ref;

  /// Saves [instruments] as my instruments in [member]'s organization. Members
  /// may update their own row; pitch range and notes stay untouched.
  Future<Either<Failure, Unit>> saveInstruments(
    OrganizationMember member,
    List<String> instruments,
  ) async {
    final result = await _ref
        .read(organizationRepositoryProvider)
        .updateMusicianProfile(
          member.organizationId,
          member.id,
          instruments: instruments,
        );
    return result.map((_) => unit);
  }

  /// Leaves [organizationId] (the server refuses it for the last admin).
  Future<Either<Failure, Unit>> leave(String organizationId) => _ref
      .read(organizationRepositoryProvider)
      .leaveOrganization(organizationId);
}

final profileActionsProvider = Provider<ProfileActions>(ProfileActions.new);

import 'package:tekartik_common_utils/common_utils_import.dart';
import 'package:tkcms_common/src/auth/roles.dart';
import 'package:tkcms_common/tkcms_firestore.dart';

// <entity>/{entity_id} * content
// <user>/{user_id}/<entity>/{entity_id} * entity id and name user cache in a synchronized database
// <entity>/access/{entity_id}/user_access/{user_id}
// <entity>/access/{entity_id}/entity_access/{user_id}
// <entity>/access/{entity_id}/invite_access/{user_id}
// <entity>/invite/{entity_id}/invite_entity/{user_id}

/// Collection id.
const tkCmsFsEntityCollectionId = 'entity';

/// Collection id.
const tkCmsFsEntityTypeAccessCollectionId = 'access';

/// Collection id.
const tkCmsFsEntityTypeInviteCollectionId = 'invite';

/// Collection id.
const tkCmsFsInviteIdCollectionId = 'invite_id';

/// Collection id.
const tkCmsFsInviteAccessCollectionId = 'invite_access';

/// Collection id.
const tkCmsFsEntityIdCollectionId = 'entity_id';

/// Collection id.
const tkCmsFsUserIdCollectionId = 'user_id';

/// Collection id.
const tkCmsFsUserAccessCollectionId = 'user_access';

/// Collection id.
const tkCmsFsEntityAccessCollectionId = 'entity_access';

/// Collection id.
const tkCmsFsInviteEntityCollectionId = 'invite_entity';

/// Collection id of the addressed email invites,
/// `invite/<entityType>/email_invite_id/<inviteId>` (see [TkCmsFsEmailInvite]).
const tkCmsFsEmailInviteIdCollectionId = 'email_invite_id';

/// Email invite status: waiting for the invitee.
const tkCmsEmailInviteStatusPending = 'pending';

/// Email invite status: the invitee accepted it, the access was granted.
const tkCmsEmailInviteStatusAccepted = 'accepted';

/// Email invite status: the invitee discarded it.
const tkCmsEmailInviteStatusDiscarded = 'discarded';

/// All email invite statuses.
const tkCmsEmailInviteStatuses = [
  tkCmsEmailInviteStatusPending,
  tkCmsEmailInviteStatusAccepted,
  tkCmsEmailInviteStatusDiscarded,
];

/// Invite code key.
const tkCmsFsInviteCodeKey = 'inviteCode'; // in invite

/// Invite email key.
const tkCmsFsInviteEmailKey = 'email'; // in invite

/// Normalize an invite email (trimmed, lower cased) so that invites created
/// and accepted with a different casing still match.
///
/// Returns null for a null or empty email.
String? tkCmsNormalizeInviteEmail(String? email) {
  var normalized = email?.trim().toLowerCase();
  if (normalized?.isEmpty ?? true) {
    return null;
  }
  return normalized;
}

var _fsBuildersInitialized = false;

/// Init fs builders.
void initTkCmsFsUserAccessBuilders() {
  if (_fsBuildersInitialized) {
    return;
  }
  _fsBuildersInitialized = true;

  // firestore
  cvAddConstructors([
    TkCmsFsUserAccess.new,
    TkCmsEditedFsUserAccess.new,
    TkCmsCvUserAccess.new,
    TkCmsFsEntityTypeInvite.new,
    TkCmsFsEntityTypeAccess.new,
    TkCmsFsInviteId.new,
    TkCmsFsEntityId.new,
    TkCmsCvEmailInvite.new,
  ]);
}

// {entity_type}/{entity_id} (TFsEntity extends TkCmsFsEntity)
// access/{entity_type}/entity_id/{entity_id}/user_access/{user_id} (TkCmsFsUserAccess) - used for checking access
// access/{entity_type}/user_id/{user_id}/entity_access/{entity_id} (TkCmsFsUserAccess) - used for user enumeration
// access/{entity_type}/user_id/{user_id}/invite_access/{invite_code} (TkCmsFsUserAccess) - used for allowing creating invite
// invite/{entity_type}/invite_id/{invite_id}/invite_entity/{entity_id} (TkCmsFsEntityInvite)
// invite/{entity_type}/email_invite_id/{invite_id} (TkCmsFsEmailInvite) - addressed invite, api only

/// Empty or no document
class TkCmsFsEntityTypeAccess extends CvFirestoreDocumentBase {
  @override
  CvFields get fields => [];
}

/// Empty or no document
class TkCmsFsEntityTypeInvite extends CvFirestoreDocumentBase {
  @override
  CvFields get fields => [];
}

/// Empty document (needed for cleanup)
class TkCmsFsInviteId extends CvFirestoreDocumentBase
    with WithServerTimestampMixin {
  /// Entity id.
  final entityId = CvField<String>('entityId');
  @override
  CvFields get fields => [entityId, ...timedMixinFields];
}

/// Invite id info.
final tkCmsFsInviteIdModel = TkCmsFsInviteId();

/// Invite entity helpers
class TkCmsFsInviteEntity<TFsEntity extends TkCmsFsEntity>
    extends CvFirestoreDocumentBase
    with WithServerTimestampMixin {
  /// Entity id.
  final entityId = CvField<String>('entityId');

  /// Entity.
  final entity = CvModelField<TFsEntity>('entity');

  /// User access.
  final userAccess = CvModelField<TkCmsCvUserAccess>('userAccess');

  /// Invite code.
  final inviteCode = CvField<String>('inviteCode');

  /// Invited email, when the invite targets a given user email.
  ///
  /// Always stored normalized (see [tkCmsNormalizeInviteEmail]), only the
  /// matching user can accept the invite.
  final email = CvField<String>('email');
  @override
  CvFields get fields => [
    entityId,
    entity,
    userAccess,
    inviteCode,
    email,
    ...timedMixinFields,
  ];
}

/// Addressed invite, `invite/<entityType>/email_invite_id/<inviteId>`.
///
/// Unlike [TkCmsFsInviteEntity] (a bearer link), only the user whose verified
/// email matches [email] can accept it, and the invitee finds it by a query on
/// [email]. Admin only data: no client reads or writes it, the server does
/// through the api. The document keeps its [status] once closed so that the
/// inviter can see what happened; the cron sweeps it later
/// (`deleteOldEmailInvites`).
class TkCmsFsEmailInvite<TFsEntity extends TkCmsFsEntity>
    extends CvFirestoreDocumentBase
    with WithServerTimestampMixin {
  /// Entity id.
  final entityId = CvField<String>('entityId');

  /// Entity, cached at creation (for its name).
  final entity = CvModelField<TFsEntity>('entity');

  /// Granted access.
  final userAccess = CvModelField<TkCmsCvUserAccess>('userAccess');

  /// Invited email, always stored normalized (see [tkCmsNormalizeInviteEmail]).
  final email = CvField<String>('email');

  /// The user that created the invite.
  final inviterUserId = CvField<String>('inviterUserId');

  /// Status, one of [tkCmsEmailInviteStatuses].
  final status = CvField<String>('status');

  /// The user that accepted the invite, once accepted.
  final acceptedUserId = CvField<String>('acceptedUserId');

  /// When the invite was accepted or discarded.
  final closedTimestamp = CvField<Timestamp>('closedTimestamp');

  /// True for a silent invite: nobody is told, the access is given as soon as
  /// a user with this verified email signs in, without anything to accept
  /// (`acceptSilentEmailInvites`). It waits until it is used or deleted.
  /// Absent for an invite the user accepts or discards.
  final silent = CvField<bool>('silent');

  @override
  CvFields get fields => [
    entityId,
    entity,
    userAccess,
    email,
    inviterUserId,
    status,
    acceptedUserId,
    closedTimestamp,
    silent,
    ...timedMixinFields,
  ];
}

/// Email invite model (field names).
final tkCmsFsEmailInviteModel = TkCmsFsEmailInvite<TkCmsFsEntity>();

/// Email invite helpers.
extension TkCmsFsEmailInviteExt on TkCmsFsEmailInvite {
  /// True while waiting for the invitee.
  bool get isPending => status.v == tkCmsEmailInviteStatusPending;

  /// True for an invite applied at sign in, with nothing to accept.
  bool get isSilent => silent.v ?? false;

  /// The api side summary.
  TkCmsCvEmailInvite toCvEmailInvite() {
    var cvInvite = TkCmsCvEmailInvite()
      ..inviteId.v = id
      ..entityId.v = entityId.v
      ..entityName.v = entity.v?.name.v
      ..email.v = email.v
      ..status.v = status.v
      ..inviterUserId.v = inviterUserId.v
      ..timestamp.v = timestamp.v?.toIso8601String();
    if (isSilent) {
      cvInvite.silent.v = true;
    }
    var access = userAccess.v;
    if (access != null) {
      cvInvite.copyAccessFrom(access);
    }
    return cvInvite;
  }
}

/// Api side summary of an email invite (not a firestore document).
class TkCmsCvEmailInvite extends CvModelBase with TkCmsCvUserAccessMixin {
  /// Invite id.
  final inviteId = CvField<String>('inviteId');

  /// Entity id.
  final entityId = CvField<String>('entityId');

  /// Entity name, when known.
  final entityName = CvField<String>('entityName');

  /// Invited email (normalized).
  final email = CvField<String>('email');

  /// Status, one of [tkCmsEmailInviteStatuses].
  final status = CvField<String>('status');

  /// The user that created the invite.
  final inviterUserId = CvField<String>('inviterUserId');

  /// Creation time (ISO 8601).
  final timestamp = CvField<String>('timestamp');

  /// True for an invite applied at sign in, with nothing to accept.
  final silent = CvField<bool>('silent');

  /// True for an invite applied at sign in, with nothing to accept.
  bool get isSilent => silent.v ?? false;

  @override
  CvFields get fields => [
    inviteId,
    entityId,
    entityName,
    email,
    status,
    inviterUserId,
    timestamp,
    silent,
    ...userAccessMixinFields,
  ];
}

/// Empty or no document
class TkCmsFsEntityId extends CvFirestoreDocumentBase {
  @override
  CvFields get fields => [];
}

/// Only during edition
class TkCmsEditedFsUserAccess extends TkCmsFsUserAccess {
  /// Name.
  final name = CvField<String?>('name');

  /// Email, informative (shown to the admins).
  final email = CvField<String?>('email');
  @override
  CvFields get fields => [name, email, ...super.fields];
}

/// The name and the email of the account of a user, stored in its accesses
/// ([TkCmsEditedFsUserAccess]) by the server when it joins an entity: what
/// the admins of the entity read of a member.
class TkCmsUserAccount {
  /// The display name, null when it has none.
  final String? name;

  /// The email, null when it has none.
  final String? email;

  /// An account.
  const TkCmsUserAccount({this.name, this.email});

  @override
  String toString() => 'TkCmsUserAccount($name, $email)';
}

/// User access on a given entity
class TkCmsFsUserAccess extends CvFirestoreDocumentBase
    with TkCmsCvUserAccessMixin {
  /// Invite id if any.
  final inviteId = CvField<String>('inviteId');

  /// User access.
  TkCmsFsUserAccess();

  /// Create an admin access.
  factory TkCmsFsUserAccess.admin() {
    var model = TkCmsFsUserAccess();
    model.grantAdminAccess();
    return model;
  }

  /// Create a super admin access.
  factory TkCmsFsUserAccess.superAdmin() {
    var model = TkCmsFsUserAccess();
    model.grantSuperAdminAccess();
    return model;
  }
  @override
  CvFields get fields => [inviteId, ...userAccessMixinFields];
}

/// User access extension.
extension TkCmsCvUserAccessCommonExt on TkCmsCvUserAccessCommon {
  /// Roles.
  List<String> get roles => role.v?.split(',') ?? <String>[];

  /// has role.
  bool hasRole(String role) => roles.contains(role);

  /// Has super admin role.
  bool get hasSuperAdminRole => hasRole(roleSuperAdmin);

  /// Has admin role.
  bool get hasAdminRole => hasRole(roleAdmin);

  /// Has user role.
  bool get hasUserRole => hasRole(roleUser);

  /// Read access.
  bool get isRead => read.v ?? false;

  /// Write access.
  bool get isWrite => write.v ?? false;

  /// Admin access.
  bool get isAdmin => admin.v ?? false;

  /// Fix access, granting read from write and write from admin.
  void fixAccess() {
    admin.v ??= false;
    if (isAdmin && !isWrite) {
      write.v = true;
    } else {
      write.v ??= false;
    }
    if (isWrite && !isRead) {
      read.v = true;
    } else {
      read.v ??= false;
    }
  }

  /// All access fields
  CvFields get userAccessFields => [read, write, admin, role];

  /// Copy access from other
  void copyAccessFrom(TkCmsCvUserAccessCommon other) {
    userAccessFields.fromCvFields(other.userAccessFields);
    fixAccess();
  }

  /// Merges [other] in, never losing anything: read, write and admin or-ed,
  /// the roles of both kept (this one's first), as an accepted invite does.
  void mergeAccessFrom(TkCmsCvUserAccessCommon other) {
    admin.v = isAdmin || other.isAdmin;
    write.v = isWrite || other.isWrite;
    read.v = isRead || other.isRead;
    var mergedRoles = <String>[];
    for (var role in [...roles, ...other.roles]) {
      if (role.isNotEmpty && !mergedRoles.contains(role)) {
        mergedRoles.add(role);
      }
    }
    if (mergedRoles.isEmpty) {
      // Absent, not null (as an access never given a role).
      role.clear();
    } else {
      role.v = mergedRoles.join(',');
    }
    fixAccess();
  }

  /// Grant admin access.
  void grantAdminAccess() {
    admin.v = true;
    fixAccess();
  }

  /// Grant super admin access.
  void grantSuperAdminAccess() {
    role.v = roleSuperAdmin;
    admin.v = true;
    fixAccess();
  }
}

/// User role.
const roleUser = tkCmsUserAccessRoleUser;

/// Admin role.
const roleAdmin = tkCmsUserAccessRoleAdmin;

/// Super admin role.
const roleSuperAdmin = tkCmsUserAccessRoleSuperAdmin;

/// Basic entity mixin with a name.
mixin TkCmsBasicEntityMixin implements CvModel {
  /// Name.
  final name = CvField<String>('name');

  /// Basic fields.
  CvFields get basicNamedEntityFields => [name];
}

/// Entity mixin with name, created, active, deleted fields.
mixin TkCmsFsEntityMixin implements CvModel {
  /// Name.
  final name = CvField<String>('name');

  /// Created timestamp.
  final created = CvField<Timestamp>('created'); // Enforced in v1
  /// Active status.
  final active = CvField<bool>('active'); // Enforced in v1
  /// Deleted status.
  final deleted = CvField<bool>('deleted');

  /// Deleted timestamp.
  final deletedTimestamp = CvField<Timestamp>('deletedTimestamp');

  /// Entity fields.
  CvFields get entityFields => [
    name,
    created,
    active,
    deleted,
    deletedTimestamp,
  ];
}

/// To extend
abstract class TkCmsFsEntity extends CvFirestoreDocumentBase
    with TkCmsFsEntityMixin {
  @override
  CvFields get fields => [...entityFields];
}

/// Testing non-abstract class
class _TkCmsFsEntity extends TkCmsFsEntity {}

/// Entity model.
final tkCmsFsEntityModel = _TkCmsFsEntity();

/// Raw doc
typedef TkCmsFsDocEntity = CvFirestoreDocument;

/// To extend
abstract class TkCmsFsBasicEntity extends CvFirestoreDocumentBase
    with TkCmsBasicEntityMixin {
  @override
  @mustCallSuper
  CvFields get fields => [...basicNamedEntityFields];
}

/// Testing non-abstract class
class _TkCmsFsBasicEntity extends TkCmsFsBasicEntity {}

/// Basic entity model.
final tkCmsFsBasicEntityModel = _TkCmsFsBasicEntity();

import 'dart:convert';

const secretRouteChannelName = 'com.keplr.vizor.vault/secret';
const secretRouteEnvelopeLimit = 4096;
const _int64Max = 0x7fffffffffffffff;

enum CredentialMethod { pin, password }

enum CredentialPurpose { unlock, current, set, confirm, delete, authorize }

enum CredentialFlow {
  unlock,
  setupCreate,
  setupRestore,
  change,
  signing,
  phrase,
  account,
  removal,
  biometricRemoval,
  signingPolicy,
}

enum CredentialAction { back, cancel, switchToPin, switchToPassword }

enum CredentialFeedback {
  none,
  mismatch,
  confirmationMismatch,
  duplicate,
  delayed,
}

enum CredentialSigningKind { amount, vote, request }

enum SecretRouteStatus {
  accepted,
  invalidRequest,
  staleRoute,
  denied,
  unavailable,
  cleanupUncertain,
  busy,
  inactive,
  expired,
}

enum SecretRouteError {
  invalidPayload,
  payloadConsumed,
  transport,
  invalidFrame,
  disposed,
}

final class SecretRouteFailure implements Exception {
  const SecretRouteFailure(this.code);
  final SecretRouteError code;

  @override
  String toString() => 'SecretRouteFailure(${code.name})';
}

T? _named<T extends Enum>(Iterable<T> values, Object? name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return null;
}

bool _positiveInt64(Object? value) =>
    value is int && value > 0 && value <= _int64Max;

bool exactSecretKeys(Map value, Set<String> keys) =>
    value.length == keys.length && value.keys.every(keys.contains);

final class SecretRouteTicket {
  const SecretRouteTicket(this.id, this.generation, this.revision);
  final int id;
  final int generation;
  final int revision;

  static const keys = {'version', 'id', 'generation', 'revision'};

  static SecretRouteTicket? parseFields(Map value) {
    if (value['version'] != 1 ||
        value['version'] is! int ||
        !_positiveInt64(value['id']) ||
        !_positiveInt64(value['generation']) ||
        !_positiveInt64(value['revision'])) {
      return null;
    }
    return SecretRouteTicket(
      value['id'] as int,
      value['generation'] as int,
      value['revision'] as int,
    );
  }

  Map<String, Object> get fields => {
    'version': 1,
    'id': id,
    'generation': generation,
    'revision': revision,
  };

  bool sameOwner(SecretRouteTicket other) =>
      id == other.id && generation == other.generation;

  @override
  bool operator ==(Object other) =>
      other is SecretRouteTicket &&
      sameOwner(other) &&
      revision == other.revision;

  @override
  int get hashCode => Object.hash(id, generation, revision);

  @override
  String toString() => 'SecretRouteTicket';
}

final class CredentialVaultLabel {
  const CredentialVaultLabel._(this.name, this.number);
  final String name;
  final int number;

  static CredentialVaultLabel? parse(Object? value) {
    if (value is! Map || !exactSecretKeys(value, {'name', 'number'})) {
      return null;
    }
    final name = value['name'];
    final number = value['number'];
    if (name is! String ||
        utf8.encode(name).length > 128 ||
        name.runes.any((r) => r < 32 || r == 127) ||
        number is! int ||
        number < 1 ||
        number > 5) {
      return null;
    }
    return CredentialVaultLabel._(name, number);
  }

  @override
  String toString() => 'CredentialVaultLabel';
}

final class CredentialSigningHeader {
  const CredentialSigningHeader._(this.kind, this.display);
  final CredentialSigningKind kind;
  final String? display;
  static final _amount = RegExp(
    r'^(?:0|[1-9][0-9]{0,7})(?:\.[0-9]{1,8})? (?:ZEC|TAZ)$',
  );

  static CredentialSigningHeader? parse(Object? value) {
    if (value is! Map) return null;
    final kind = _named(CredentialSigningKind.values, value['kind']);
    if (kind == null) return null;
    if (kind != CredentialSigningKind.amount) {
      return exactSecretKeys(value, {'kind'})
          ? CredentialSigningHeader._(kind, null)
          : null;
    }
    final display = value['display'];
    if (!exactSecretKeys(value, {'kind', 'display'}) ||
        display is! String ||
        display.length > 32 ||
        !_amount.hasMatch(display)) {
      return null;
    }
    return CredentialSigningHeader._(kind, display);
  }

  @override
  String toString() => 'CredentialSigningHeader';
}

/// Public presentation metadata. It is not an authentication or custody grant.
final class CredentialRouteFrame {
  const CredentialRouteFrame._({
    required this.ticket,
    required this.flow,
    required this.purpose,
    required this.method,
    required this.actions,
    required this.feedback,
    required this.remainingMs,
    required this.vault,
    required this.signing,
  });
  final SecretRouteTicket ticket;
  final CredentialFlow flow;
  final CredentialPurpose purpose;
  final CredentialMethod method;
  final Set<CredentialAction> actions;
  final CredentialFeedback feedback;
  final int remainingMs;
  final CredentialVaultLabel? vault;
  final CredentialSigningHeader? signing;

  bool get isSetup =>
      flow == CredentialFlow.setupCreate || flow == CredentialFlow.setupRestore;
  bool get combinedPassword =>
      method == CredentialMethod.password && purpose == CredentialPurpose.set;

  static CredentialRouteFrame? parse(Object? value) {
    if (value is! Map ||
        !exactSecretKeys(value, {
          ...SecretRouteTicket.keys,
          'flow',
          'purpose',
          'method',
          'actions',
          'feedback',
          'remainingMs',
          'vault',
          'signing',
        })) {
      return null;
    }
    final ticket = SecretRouteTicket.parseFields(value);
    final flow = _named(CredentialFlow.values, value['flow']);
    final purpose = _named(CredentialPurpose.values, value['purpose']);
    final method = _named(CredentialMethod.values, value['method']);
    final feedback = _named(CredentialFeedback.values, value['feedback']);
    final remaining = value['remainingMs'];
    final rawActions = value['actions'];
    if (ticket == null ||
        flow == null ||
        purpose == null ||
        method == null ||
        feedback == null ||
        remaining is! int ||
        remaining < 0 ||
        remaining > 3600000 ||
        (feedback == CredentialFeedback.delayed) != (remaining > 0) ||
        rawActions is! List ||
        rawActions.length > 3) {
      return null;
    }
    final actions = <CredentialAction>{};
    for (final raw in rawActions) {
      final action = _named(CredentialAction.values, raw);
      if (action == null || !actions.add(action)) return null;
    }
    if (actions.contains(CredentialAction.switchToPin) &&
        actions.contains(CredentialAction.switchToPassword)) {
      return null;
    }
    if (flow != CredentialFlow.unlock &&
        actions.any(
          (a) =>
              a == CredentialAction.switchToPin ||
              a == CredentialAction.switchToPassword,
        )) {
      return null;
    }
    if ((method == CredentialMethod.pin &&
            actions.contains(CredentialAction.switchToPin)) ||
        (method == CredentialMethod.password &&
            actions.contains(CredentialAction.switchToPassword))) {
      return null;
    }
    if (flow == CredentialFlow.unlock && purpose != CredentialPurpose.unlock) {
      return null;
    }
    final setup =
        flow == CredentialFlow.setupCreate ||
        flow == CredentialFlow.setupRestore;
    if (setup &&
        purpose != CredentialPurpose.set &&
        purpose != CredentialPurpose.confirm) {
      return null;
    }
    if (purpose == CredentialPurpose.confirm &&
        method == CredentialMethod.password) {
      return null;
    }
    final vault = value['vault'] == null
        ? null
        : CredentialVaultLabel.parse(value['vault']);
    final signing = value['signing'] == null
        ? null
        : CredentialSigningHeader.parse(value['signing']);
    if ((value['vault'] != null && vault == null) ||
        (value['signing'] != null && signing == null)) {
      return null;
    }
    if ((setup ||
            flow == CredentialFlow.unlock ||
            flow == CredentialFlow.signing) &&
        vault != null) {
      return null;
    }
    if ((flow == CredentialFlow.signing) != (signing != null)) return null;
    if (flow == CredentialFlow.signing &&
        purpose != CredentialPurpose.authorize) {
      return null;
    }
    return CredentialRouteFrame._(
      ticket: ticket,
      flow: flow,
      purpose: purpose,
      method: method,
      actions: Set.unmodifiable(actions),
      feedback: feedback,
      remainingMs: remaining,
      vault: vault,
      signing: signing,
    );
  }

  @override
  String toString() => 'CredentialRouteFrame';
}

enum CredentialConcealReason {
  completed,
  back,
  cancelled,
  biometric,
  background,
  capture,
  expired,
  replaced,
  unavailable,
}

CredentialConcealReason? parseCredentialConcealReason(Object? value) =>
    _named(CredentialConcealReason.values, value);

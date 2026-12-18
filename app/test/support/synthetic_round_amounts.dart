/// Display amounts for round review JSON that a test built or changed itself.
///
/// Production reads these values from Rust's round review projection
/// (`member_amounts` and the presentation in
/// crates/vault-mobile/src/spend_api/presentation.rs), and the review display
/// fixtures pin the decoded values to Rust's typed-model projection. A
/// hand-built or edited fixture never passed through that projection, so this
/// mirror fills in what Rust would emit for the same facts. Unmodified Rust
/// captures keep their own values; use this only after editing a review.
Map<String, dynamic> withSyntheticRoundAmounts(Map<String, dynamic> round) {
  final content = round['content'];
  if (content is! Map || content['presentation'] is! Map) return round;
  final edges = [
    for (final edge in (content['verified_intermediates'] as List? ?? const []))
      edge as Map,
  ];
  bool intermediate(int ordinal, Map output) => edges.any(
    (edge) =>
        edge['parent_ordinal'] == ordinal &&
        edge['pool'] == output['pool'] &&
        edge['action_index'] == output['action_index'],
  );
  var shown = false;
  var unlisted = 0;
  for (final raw in content['members'] as List) {
    final envelope = raw as Map;
    final member = _Member(envelope['review'] as Map);
    final ordinal = envelope['ordinal'] as int;
    envelope['amounts'] = member.amounts();
    final current = member.outputs.where((o) => !intermediate(ordinal, o));
    shown |= current.any(member.primary);
    if (!member.saplingMove) unlisted += member.sum(current.where(_change));
  }
  final presentation = content['presentation'] as Map;
  presentation['external_outgoing_zat'] = [
    for (final pool in content['pools'] as List)
      (pool as Map)['external_output_zat'] as int,
  ].fold<int>(0, (sum, value) => sum + value);
  presentation['unlisted_change_zat'] = shown ? unlisted : 0;
  presentation.remove('vault_funds_zat');
  if (presentation['action'] == 'tex_payment') {
    final transfer = (content['members'] as List).first as Map;
    presentation['vault_funds_zat'] =
        (edges.single['value_zat'] as int) +
        ((transfer['review'] as Map)['fee_zat'] as int);
  }
  return round;
}

bool _change(Map output) => output['role'] == 'owned_internal';

final class _Member {
  _Member(Map review)
    : outputs = [for (final output in review['outputs'] as List) output as Map],
      saplingSpends = (review['required_signatures'] as List).any(
        (signature) => (signature as Map)['pool'] == 'sapling',
      ),
      saplingActions = (review['action_counts'] as List).any(
        (count) => (count as Map)['pool'] == 'sapling',
      );

  final List<Map> outputs;
  final bool saplingSpends;
  final bool saplingActions;

  int amount(Map output) => output['amount_zat'] as int;
  int sum(Iterable<Map> values) =>
      values.fold(0, (total, output) => total + amount(output));

  bool destination(Map output) =>
      !_change(output) && (!saplingSpends || amount(output) > 0);

  bool get saplingMove =>
      saplingActions &&
      outputs.every((output) => output['role'] != 'external_payment') &&
      !outputs.any(
        (output) => destination(output) && output['pool'] == 'transparent',
      );

  bool primary(Map output) =>
      saplingMove ? amount(output) > 0 : destination(output);

  Map<String, int> amounts() {
    final destinations = outputs.where(destination);
    final paying = destinations.where(
      (output) =>
          output['role'] == 'external_payment' ||
          output['role'] == 'claimed_own_payment',
    );
    final change = sum(outputs.where(_change));
    return {
      'destination_zat': paying.isNotEmpty
          ? sum(paying)
          : saplingMove || destinations.isEmpty
          ? sum(outputs)
          : sum(destinations),
      'change_zat': change,
      'retained_zat': saplingMove ? sum(outputs) : change,
      'unlisted_change_zat': outputs.any(primary) && !saplingMove ? change : 0,
    };
  }
}

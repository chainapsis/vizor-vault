import 'dart:convert';

/// Repeats a single independent member for bounded rendering tests only.
/// This projection is not a native-admitted operation or capacity measurement.
Map<String, dynamic> repeatIndependentRoundMembers(
  Map<String, dynamic> source, {
  required int count,
}) {
  if (count < 1 || count > 40) throw RangeError.range(count, 1, 40);
  final result = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  final content = result['content'] as Map<String, dynamic>;
  final original = (content['members'] as List).single as Map<String, dynamic>;
  final first = result['first_ordinal'] as int;
  result['end_ordinal'] = first + count;
  content['members'] = [
    for (var index = 0; index < count; index++)
      {...original, 'global_ordinal': first + index},
  ];
  for (final key in ['fee_zat', 'total_leaving_zat']) {
    content[key] = (content[key] as int) * count;
  }
  for (final value in content['pools'] as List) {
    final pool = value as Map<String, dynamic>;
    for (final key in [
      'input_zat',
      'owned_output_zat',
      'external_output_zat',
    ]) {
      pool[key] = (pool[key] as int) * count;
    }
    pool['net_zat'] = (int.parse(pool['net_zat'] as String) * count).toString();
  }
  return result;
}

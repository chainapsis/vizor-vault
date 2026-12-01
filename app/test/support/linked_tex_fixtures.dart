// Public presentation facts for the linked TEX parser and widget tests.
Map<String, dynamic> linkedTexReviewFields() => {
  'network': 'testnet',
  'account_commitment': List<int>.filled(32, 0x27),
  'expiry_height': 100051,
  'funding_input_zat': 100000,
  'shielded_change_zat': 0,
  'ephemeral_value_zat': 85000,
  'funding_fee_zat': 15000,
  'recipient_value_zat': 75000,
  'payment_fee_zat': 10000,
  'total_debit_zat': 100000,
  'ephemeral_index': 0,
  'ephemeral_output_index': 0,
  'recipient_p2pkh_hash': List<int>.filled(20, 4),
  'recipient_tex_address': 'textest1qszqgpqyqszqgpqyqszqgpqyqszqgpqyeujf00',
};

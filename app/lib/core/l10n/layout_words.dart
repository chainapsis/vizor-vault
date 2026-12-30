final _spaces = RegExp(r'[^\S\u00a0\u2007\u202f]+', unicode: true);
final _units = RegExp(
  r'[\u2e80-\u9fff\uff00-\uffef]|[^\u2e80-\u9fff\uff00-\uffef]+',
);

/// The pieces a line can break between, for finding the narrowest column a
/// text fits. Chinese has no spaces: split on them alone, a whole sentence
/// counts as one unbreakable word. Nonbreaking spaces keep a name whole.
Iterable<String> layoutWords(String text) => text
    .split(_spaces)
    .expand((word) => _units.allMatches(word).map((match) => match[0]!));

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'schema 2 account receipt preserves the published schema 1 QR bytes',
    () {
      final metadata = jsonDecode(
        File('../fixtures/app/wire-compaction-provenance.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final published = (metadata['files'] as List).singleWhere(
        // Use the original path recorded in the frozen publication.
        (row) => row['path'] == 'app/test/fixtures/account-display.json',
      ) as Map<String, dynamic>;
      final result = Process.runSync('python3', [
        '-I',
        '-c',
        '''import hashlib,json,pathlib
raw=pathlib.Path('../fixtures/app/account-display.json').read_bytes()
current=json.loads(raw)
assert current['protocolVersion']==2 and current.pop('walletStartHeight') is None
current['protocolVersion']=1
published=json.dumps(current,separators=(',',':')).encode()
print(json.dumps(dict(bytes=len(published),sha256=hashlib.sha256(published).hexdigest(),activeSha256=hashlib.sha256(raw).hexdigest())))''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final measured =
          jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(measured['bytes'], published['bytes']);
      expect(measured['sha256'], published['sha256']);
      expect(
        measured['activeSha256'],
        '7f1b039fc73ca5097cdbade7962763a5b8f7a0703da68be2fe74315ebd2d3cd3',
      );
    },
  );
}

import 'home_art.dart';

/// App-local presentation preference, separate from wallet and pairing data.
abstract interface class HomeArtStore {
  Future<HomeArt> read();
  Future<void> write(HomeArt value);
}

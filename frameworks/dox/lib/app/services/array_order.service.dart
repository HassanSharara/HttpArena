import 'package:dox_core/dox_core.dart';

/// Changes the order of every list in a JSON document of any structure.
@Inject()
class ArrayOrderService {
  /// Reverses each list in [value], at every depth, and then rotates it
  /// right by [k] places. The lists change in place.
  void reorder(Object? value, int k) {
    if (value is Map<String, dynamic>) {
      for (Object? child in value.values) {
        reorder(child, k);
      }
    } else if (value is List<dynamic>) {
      for (int i = 0; i < value.length; i++) {
        reorder(value[i], k);
      }
      if (value.length < 2) return;
      // the two steps together: reverse the first k items, and the rest
      int split = k % value.length;
      _reverse(value, 0, split);
      _reverse(value, split, value.length);
    }
  }

  void _reverse(List<dynamic> list, int start, int end) {
    for (int i = start, j = end - 1; i < j; i++, j--) {
      dynamic item = list[i];
      list[i] = list[j];
      list[j] = item;
    }
  }
}

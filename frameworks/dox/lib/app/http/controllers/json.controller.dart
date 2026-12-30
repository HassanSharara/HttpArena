import 'package:dox_core/dox_core.dart';
import 'package:httparena_dox/app/dtos/dataset_item.dart';
import 'package:httparena_dox/app/services/array_order.service.dart';
import 'package:httparena_dox/app/services/dataset.service.dart';

@Inject()
class JsonController {
  JsonController(this.dataset, this.arrayOrder);

  final DatasetService dataset;
  final ArrayOrderService arrayOrder;

  /// GET /json/{count}?m=N
  ItemList items(DoxRequest req) {
    int count = int.tryParse('${req.param['count']}') ?? 0;
    List<DatasetItem> items = dataset.take(count, req.integer('m', 1));
    return ItemList(items: items, count: items.length);
  }

  /// POST /json?k=N: a JSON document of any structure comes back with all
  /// its lists in another order. A body that is not JSON gets a 400.
  Object? reorder(DoxRequest req) {
    // only the query: the document can have a key k of its own
    int? k = int.tryParse('${req.query['k']}');
    if (k == null || k < 0) {
      throw BadRequestException(message: 'k must be a whole number from 0');
    }
    Object? document = req.requestBody.json;
    if (document is! Map && document is! List) {
      throw BadRequestException(message: 'The body must be an object or a list');
    }
    arrayOrder.reorder(document, k);
    return document;
  }
}

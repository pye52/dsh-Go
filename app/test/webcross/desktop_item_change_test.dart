import 'package:dsh_app/webcross/desktop/desktop_item_change.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('applies an order locally and keeps unchanged summaries', () {
    final previous = [(id: 'a', marker: Object()), (id: 'b', marker: Object())];
    final added = (id: 'c', marker: Object());
    final change = DesktopItemChange(2, [added], ['b'], ['c', 'a']);
    final result = change.apply(previous, (row) => row.id);
    expect(result, [added, previous.first]);
    expect(result?.last.marker, same(previous.first.marker));
  });

  test('reports an order with a missing entry', () {
    const change = DesktopItemChange<String>(2, [], [], ['c', 'a']);
    expect(change.apply(['a'], (id) => id), isNull);
  });
}

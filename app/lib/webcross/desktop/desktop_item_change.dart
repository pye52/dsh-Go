import '../protocol/wire.dart';

class DesktopItemChange<T> {
  const DesktopItemChange(this.revision, this.upsert, this.remove, this.order);

  factory DesktopItemChange.fromJson(Json json, T Function(Json) parse) => DesktopItemChange(
    field<int>(json, 'revision'),
    rows(json, 'upsert', parse),
    field<List<Object?>>(json, 'remove').cast<String>(),
    field<List<Object?>?>(json, 'order')?.cast<String>(),
  );

  final int revision;
  final List<T> upsert;
  final List<String> remove;
  final List<String>? order;

  List<T>? apply(List<T> current, String Function(T) id) {
    final byId = {for (final row in current) id(row): row};
    for (final key in remove) {
      byId.remove(key);
    }
    for (final row in upsert) {
      byId[id(row)] = row;
    }
    final ids = order ?? current.map(id).toList(growable: false);
    if (ids.length != byId.length || ids.toSet().length != ids.length || !ids.every(byId.containsKey)) return null;
    return List.unmodifiable(ids.map((id) => byId[id]!));
  }
}

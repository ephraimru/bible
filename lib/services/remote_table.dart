import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

/// A date-time without a UTC offset, as the models' `toJson` writes them.
final _localIsoDate = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?$');

/// A date-time with a UTC offset (`Z` or `+hh:mm`), as stored on the server.
final _offsetIsoDate =
    RegExp(r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}(:?\d{2})?)$');

/// Rewrites every date-time string in [value] with [convert].
Object? _mapDates(Object? value, RegExp pattern, String Function(DateTime) convert) {
  if (value is String) {
    if (!pattern.hasMatch(value)) return value;
    final parsed = DateTime.tryParse(value);
    return parsed == null ? value : convert(parsed);
  }
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), _mapDates(v, pattern, convert)));
  }
  if (value is List) {
    return value.map((v) => _mapDates(v, pattern, convert)).toList();
  }
  return value;
}

/// Stores dates in UTC, so people in different time zones see the same
/// moment.
Map<String, dynamic> toServerJson(Map<String, dynamic> json) =>
    _mapDates(json, _localIsoDate, (d) => d.toUtc().toIso8601String())
        as Map<String, dynamic>;

/// Turns stored UTC dates back into local time for the models.
Map<String, dynamic> fromServerJson(Map<String, dynamic> json) =>
    _mapDates(json, _offsetIsoDate, (d) => d.toLocal().toIso8601String())
        as Map<String, dynamic>;

/// Follows [live] (Supabase Realtime). If live updates fail, for example on
/// a poor connection, it switches to calling [poll] every [every] instead,
/// so screens keep updating.
Stream<T> liveWithFallback<T>(
  Stream<T> live,
  Future<T> Function() poll, {
  Duration every = const Duration(seconds: 5),
}) {
  late final StreamController<T> controller;
  StreamSubscription<T>? subscription;
  Timer? timer;

  Future<void> pollOnce() async {
    try {
      final value = await poll();
      if (!controller.isClosed) controller.add(value);
    } catch (_) {
      // Try again on the next tick.
    }
  }

  void startPolling() {
    subscription?.cancel();
    subscription = null;
    if (timer != null) return;
    pollOnce();
    timer = Timer.periodic(every, (_) => pollOnce());
  }

  controller = StreamController<T>(
    onListen: () {
      subscription = live.listen(controller.add, onError: (Object _) => startPolling());
    },
    onCancel: () async {
      timer?.cancel();
      await subscription?.cancel();
    },
  );
  return controller.stream;
}

/// A Supabase table that keeps each model as a JSON document in its `data`
/// column (see supabase/setup.sql), keyed by [keyColumn].
class RemoteTable<T> {
  RemoteTable(
    this.name,
    this._fromJson,
    this._toJson, {
    this.keyColumn = 'id',
    Map<String, dynamic> Function(T value)? columns,
    Map<String, dynamic> Function(Map<String, dynamic> row)? fixRow,
  })  : _columns = columns,
        _fixRow = fixRow;

  final String name;
  final String keyColumn;
  final T Function(Map<String, dynamic> json) _fromJson;
  final Map<String, dynamic> Function(T value) _toJson;

  /// Extra real columns to write with a value (owner, parent IDs).
  final Map<String, dynamic> Function(T value)? _columns;

  /// Fills in document fields the server does not store (such as email).
  final Map<String, dynamic> Function(Map<String, dynamic> data)? _fixRow;

  SupabaseClient get _client => Supabase.instance.client;

  /// A query on this table, for filters the helpers below don't cover.
  SupabaseQueryBuilder get table => _client.from(name);

  T decode(Map<String, dynamic> row) {
    var data = fromServerJson(Map<String, dynamic>.from(row['data'] as Map? ?? {}));
    if (_fixRow != null) data = _fixRow(data);
    return _fromJson(data);
  }

  List<T> decodeAll(List<Map<String, dynamic>> rows) => rows.map(decode).toList();

  Map<String, dynamic> _encodeRow(String key, T value) => {
        keyColumn: key,
        ...?_columns?.call(value),
        'data': toServerJson(_toJson(value)),
      };

  Future<T?> get(String key) async {
    final row = await table.select().eq(keyColumn, key).maybeSingle();
    return row == null ? null : decode(row);
  }

  /// Every row the signed-in user may read (capped at [limit]).
  Future<List<T>> all({int limit = 500}) async =>
      decodeAll(await table.select().limit(limit));

  /// Inserts [value], or replaces it if [key] exists.
  Future<void> put(String key, T value) async {
    await table.upsert(_encodeRow(key, value), onConflict: keyColumn);
  }

  Future<void> delete(String key) async {
    await table.delete().eq(keyColumn, key);
  }

  /// Merges [updates] (model field name -> JSON value) into the stored
  /// document. Returns the updated model, or null if [key] does not exist
  /// or the signed-in user may not change it.
  Future<T?> update(String key, Map<String, dynamic> updates) async {
    final row = await table.select('data').eq(keyColumn, key).maybeSingle();
    if (row == null) return null;
    final merged = Map<String, dynamic>.from(row['data'] as Map? ?? {})
      ..addAll(toServerJson(updates));
    // No rows come back when the security rules don't allow the change.
    final updated = await table.update({'data': merged}).eq(keyColumn, key).select();
    return updated.isEmpty ? null : decode(updated.first);
  }

  /// Emits the row with [key] now and after every change (null if missing).
  Stream<T?> watchKey(String key) => liveWithFallback(
        table
            .stream(primaryKey: [keyColumn])
            .eq(keyColumn, key)
            .map((rows) => rows.isEmpty ? null : decode(rows.first)),
        () => get(key),
      );
}

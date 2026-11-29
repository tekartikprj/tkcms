import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:tkcms_common/src/api/api_command_def.dart';

/// The version of the catalog format, the `version` of
/// [tkCmsApiCommandCatalog].
const tkCmsApiCommandCatalogVersion = 1;

/// The catalog of the commands declared by [server]:
/// `{"version": 1, "commands": [...]}`, each command the
/// [ApiCommandDef.toJson] of a declaration.
///
/// The commands are sorted by `name`, then `app` (none first), then by their
/// json text (two declarations of the same name and app keep an order of
/// their own), and the keys of every map are sorted at every level: the same
/// declarations give the same json text whatever their order.
Map<String, Object?> tkCmsApiCommandCatalog(ApiCommandCatalogProvider server) {
  var entries = [
    for (var def in server.commandDefs)
      if (_sortedKeys(def.toJson()) case Map<String, Object?> command)
        (command: command, text: jsonEncode(command)),
  ];
  entries.sort((a, b) {
    var compare = (a.command['name'] as String).compareTo(
      b.command['name'] as String,
    );
    if (compare == 0) {
      compare = _compareApp(
        a.command['app'] as String?,
        b.command['app'] as String?,
      );
    }
    if (compare == 0) {
      compare = a.text.compareTo(b.text);
    }
    return compare;
  });
  // Keys in sorted order.
  return <String, Object?>{
    'commands': [for (var entry in entries) entry.command],
    'version': tkCmsApiCommandCatalogVersion,
  };
}

/// The hash of a [catalog] (see [tkCmsApiCommandCatalog]): the first 12
/// lowercase hex characters of the sha256 of its json text (`jsonEncode`, no
/// spaces), its map keys sorted first.
///
/// What the `info` command answers in `catalog`: a catalog, built or decoded
/// from its json, always gives the same hash.
String tkCmsApiCommandCatalogHash(Map<String, Object?> catalog) {
  var text = jsonEncode(_sortedKeys(catalog));
  return sha256.convert(utf8.encode(text)).toString().substring(0, 12);
}

/// No app (every app) first.
int _compareApp(String? a, String? b) {
  if (a == null) {
    return b == null ? 0 : -1;
  }
  if (b == null) {
    return 1;
  }
  return a.compareTo(b);
}

/// A copy of [value] whose maps (at every level) have their keys sorted.
Object? _sortedKeys(Object? value) {
  if (value is Map) {
    var entries = value.entries.toList()
      ..sort((a, b) => a.key.toString().compareTo(b.key.toString()));
    return <String, Object?>{
      for (var entry in entries) entry.key.toString(): _sortedKeys(entry.value),
    };
  }
  if (value is List) {
    return [for (var item in value) _sortedKeys(item)];
  }
  return value;
}

import 'package:cv/cv.dart';

/// Who can call an api command, as declared by the command.
///
/// The json value is the enum name.
enum ApiCommandAccess {
  /// Anyone, no signed in user needed.
  public,

  /// A signed in user.
  user,

  /// A signed in user with a right on the entity of the command.
  entity,

  /// An admin of the app.
  appAdmin,
}

/// The declaration of an api command: what the api explorer lists.
///
/// The query and result models are given as factories (not types): a generic
/// model such as `FsCmsEntityCreateApiQuery<T>` has no builder per
/// instantiation, only the caller knows which one it means.
class ApiCommandDef {
  /// The declaration.
  ///
  /// [name] is the command name sent in the api request. [description] is a
  /// short sentence for the explorer. [access] tells who can call it, defaults
  /// to [ApiCommandAccess.public]. [readOnly] is true when the command never
  /// writes. [newQuery] creates an empty query model (null when the command
  /// takes no data), [newResult] an empty result model (null when unknown).
  /// [app] limits the command to an app id (null for every app). [aliasOf] is
  /// the name of the command this one is an alias of.
  ApiCommandDef({
    required this.name,
    required this.description,
    this.access = ApiCommandAccess.public,
    this.readOnly = false,
    this.newQuery,
    this.newResult,
    this.app,
    this.aliasOf,
  });

  /// The command name sent in the api request.
  final String name;

  /// A short sentence describing the command.
  final String description;

  /// Who can call the command.
  final ApiCommandAccess access;

  /// True when the command never writes.
  final bool readOnly;

  /// Creates an empty query model, null when the command takes no data.
  final CvModel Function()? newQuery;

  /// Creates an empty result model, null when the result is not described.
  final CvModel Function()? newResult;

  /// The app id the command is limited to, null for every app.
  final String? app;

  /// The name of the command this one is an alias of, if any.
  final String? aliasOf;

  /// The catalog entry: `name`, `description`, `inputSchema`, `resultSchema`
  /// (left out without [newResult]), `readOnly`, `access`, `app` and
  /// `aliasOf` (the last two left out when null).
  ///
  /// `inputSchema` is an empty object schema without [newQuery].
  Map<String, Object?> toJson() {
    var query = newQuery?.call();
    var result = newResult?.call();
    return <String, Object?>{
      'name': name,
      'description': description,
      'inputSchema': query == null
          ? <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{},
            }
          : tkCmsCvModelJsonSchema(query),
      'resultSchema': ?(result == null ? null : tkCmsCvModelJsonSchema(result)),
      'readOnly': readOnly,
      'access': access.name,
      'app': ?app,
      'aliasOf': ?aliasOf,
    };
  }
}

/// A source of command declarations (a server handler, an app).
abstract interface class ApiCommandCatalogProvider {
  /// The commands declared by the provider.
  List<ApiCommandDef> get commandDefs;
}

/// The json schema of a cv [model] (its fields, not its values).
///
/// Basic fields give `string`, `integer`, `number`, `boolean`, `object` (maps)
/// and `array` (with `items` for a typed list); a type that is none of them
/// gives an empty (any) schema. A nested model gives its own object schema; a
/// nested model without registered builder, or already being walked (a model
/// containing itself, directly or through a list), gives an `object` without
/// properties: a missing builder never fails the schema. Any other error (a
/// builder or a constructor that throws) propagates.
Map<String, Object?> tkCmsCvModelJsonSchema(CvModel model) =>
    _modelSchema(model, <Type>{});

Map<String, Object?> _modelSchema(CvModel model, Set<Type> walking) {
  var type = model.runtimeType;
  walking.add(type);
  try {
    var properties = <String, Object?>{};
    for (var field in model.fields) {
      properties[field.name] = _fieldSchema(field, walking);
    }
    return <String, Object?>{'type': 'object', 'properties': properties};
  } finally {
    walking.remove(type);
  }
}

Map<String, Object?> _fieldSchema(CvField field, Set<Type> walking) {
  if (field is CvModelListField) {
    return <String, Object?>{
      'type': 'array',
      'items': _nestedSchema(() => field.create(_emptyMap), walking),
    };
  }
  if (field is CvListField) {
    return <String, Object?>{
      'type': 'array',
      'items': _valueSchema(
        field.itemType,
        isMap: field is CvListField<Map?>,
        isList: field is CvListField<List?>,
      ),
    };
  }
  if (field is CvModelMapField) {
    return _objectSchema();
  }
  if (field is CvModelField) {
    return _nestedSchema(() => field.create(_emptyMap), walking);
  }
  return _valueSchema(
    field.type,
    isMap: field is CvField<Map?>,
    isList: field is CvField<List?>,
  );
}

const _emptyMap = <String, Object?>{};

Map<String, Object?> _objectSchema() => <String, Object?>{'type': 'object'};

/// The schema of the model a field creates, an empty object schema when it
/// cannot be created (no builder registered) or is being walked.
Map<String, Object?> _nestedSchema(
  CvModel Function() create,
  Set<Type> walking,
) {
  CvModel nested;
  try {
    nested = create();
  } on CvBuilderException {
    // No builder registered for the nested type: the schema must still build.
    // Any other error (a failing builder) is a programming error, it
    // propagates.
    return _objectSchema();
  }
  if (walking.contains(nested.runtimeType)) {
    return _objectSchema();
  }
  return _modelSchema(nested, walking);
}

Type _typeOf<T>() => T;

final _scalarSchemas = <Type, String>{
  String: 'string',
  _typeOf<String?>(): 'string',
  int: 'integer',
  _typeOf<int?>(): 'integer',
  double: 'number',
  _typeOf<double?>(): 'number',
  num: 'number',
  _typeOf<num?>(): 'number',
  bool: 'boolean',
  _typeOf<bool?>(): 'boolean',
};

/// The schema of a value of [type]; [isMap] and [isList] tell whether it is a
/// map or a list (any type arguments).
///
/// Maps and lists are told by a type check of their field (the type
/// arguments of a generic are kept at runtime, and a field of a
/// `Map<String, Object?>` is a `CvField<Map?>`), never by the name of
/// [type]: a name a compiler may change (minified js) would change the
/// schema, and so the catalog hash, from one build of the same code to
/// another.
Map<String, Object?> _valueSchema(
  Type type, {
  required bool isMap,
  required bool isList,
}) {
  var scalar = _scalarSchemas[type];
  if (scalar != null) {
    return <String, Object?>{'type': scalar};
  }
  if (isMap) {
    return _objectSchema();
  }
  if (isList) {
    return <String, Object?>{'type': 'array'};
  }
  return <String, Object?>{};
}

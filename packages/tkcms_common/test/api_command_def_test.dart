import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_api.dart';

class _Inner extends CvModelBase {
  final name = CvField<String>('name');

  @override
  CvFields get fields => [name];
}

class _NoBuilder extends CvModelBase {
  final name = CvField<String>('name');

  @override
  CvFields get fields => [name];
}

class _Basic extends CvModelBase {
  final s = CvField<String>('s');
  final i = CvField<int>('i');
  final d = CvField<double>('d');
  final n = CvField<num>('n');
  final b = CvField<bool>('b');
  final m = CvField<Map>('m');

  @override
  CvFields get fields => [s, i, d, n, b, m];
}

class _Lists extends CvModelBase {
  final tags = CvListField<String>('tags');

  @override
  CvFields get fields => [tags];
}

class _Generics extends CvModelBase {
  final stringMap = CvField<Map<String, Object?>>('stringMap');
  final stringList = CvField<List<String>>('stringList');
  final maps = CvListField<Map>('maps');
  final lists = CvListField<List<int>>('lists');
  final any = CvField<Object>('any');

  @override
  CvFields get fields => [stringMap, stringList, maps, lists, any];
}

class _Nested extends CvModelBase {
  final inner = CvModelField<_Inner>('inner');
  final inners = CvModelListField<_Inner>('inners');
  final missing = CvModelField<_NoBuilder>('missing');

  @override
  CvFields get fields => [inner, inners, missing];
}

class _Node extends CvModelBase {
  final name = CvField<String>('name');
  final child = CvModelField<_Node>('child');
  final children = CvModelListField<_Node>('children');

  @override
  CvFields get fields => [name, child, children];
}

class _Throwing extends CvModelBase {
  _Throwing() {
    throw StateError('boom');
  }

  @override
  CvFields get fields => [];
}

class _HoldsThrowing extends CvModelBase {
  final throwing = CvModelField<_Throwing>.builder(
    'throwing',
    builder: (_) => throw StateError('boom'),
  );

  @override
  CvFields get fields => [throwing];
}

class _Generic<T> extends CvModelBase {
  final value = CvField<String>('value');

  @override
  CvFields get fields => [value];
}

void main() {
  cvAddConstructor(_Inner.new);
  cvAddConstructor(_Basic.new);
  cvAddConstructor(_Lists.new);
  cvAddConstructor(_Nested.new);
  cvAddConstructor(_Node.new);

  group('api_command_def', () {
    test('schema of basic fields', () {
      expect(tkCmsCvModelJsonSchema(_Basic()), {
        'type': 'object',
        'properties': {
          's': {'type': 'string'},
          'i': {'type': 'integer'},
          'd': {'type': 'number'},
          'n': {'type': 'number'},
          'b': {'type': 'boolean'},
          'm': {'type': 'object'},
        },
      });
    });
    test('schema of lists', () {
      expect(tkCmsCvModelJsonSchema(_Lists()), {
        'type': 'object',
        'properties': {
          'tags': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
      });
    });
    test('schema of generic maps and lists', () {
      // Told by type checks, the same on every compiler (vm, node).
      expect(tkCmsCvModelJsonSchema(_Generics()), {
        'type': 'object',
        'properties': {
          'stringMap': {'type': 'object'},
          'stringList': {'type': 'array'},
          'maps': {
            'type': 'array',
            'items': {'type': 'object'},
          },
          'lists': {
            'type': 'array',
            'items': {'type': 'array'},
          },
          'any': <String, Object?>{},
        },
      });
    });
    test('schema of nested models', () {
      var innerSchema = {
        'type': 'object',
        'properties': {
          'name': {'type': 'string'},
        },
      };
      expect(tkCmsCvModelJsonSchema(_Nested()), {
        'type': 'object',
        'properties': {
          'inner': innerSchema,
          'inners': {'type': 'array', 'items': innerSchema},
          'missing': {'type': 'object'},
        },
      });
    });
    test('schema of a self reference', () {
      var schema = tkCmsCvModelJsonSchema(_Node());
      expect(schema, {
        'type': 'object',
        'properties': {
          'name': {'type': 'string'},
          'child': {'type': 'object'},
          'children': {
            'type': 'array',
            'items': {'type': 'object'},
          },
        },
      });
    });
    test('schema of a throwing nested builder', () {
      expect(
        () => tkCmsCvModelJsonSchema(_HoldsThrowing()),
        throwsA(isA<StateError>()),
      );
    });
    test('schema of an unregistered generic model', () {
      expect(tkCmsCvModelJsonSchema(_Generic<int>()), {
        'type': 'object',
        'properties': {
          'value': {'type': 'string'},
        },
      });
    });
    test('toJson', () {
      var def = ApiCommandDef(
        name: 'my-command',
        description: 'Does something',
        access: ApiCommandAccess.appAdmin,
        readOnly: true,
        newQuery: _Lists.new,
        newResult: _Inner.new,
        app: 'my-app',
        aliasOf: 'other-command',
      );
      expect(def.toJson(), {
        'name': 'my-command',
        'description': 'Does something',
        'inputSchema': tkCmsCvModelJsonSchema(_Lists()),
        'resultSchema': tkCmsCvModelJsonSchema(_Inner()),
        'readOnly': true,
        'access': 'appAdmin',
        'app': 'my-app',
        'aliasOf': 'other-command',
      });
    });
    test('toJson without models', () {
      var def = ApiCommandDef(name: 'echo', description: 'Echo');
      expect(def.toJson(), {
        'name': 'echo',
        'description': 'Echo',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'readOnly': false,
        'access': 'public',
      });
    });
    test('access values', () {
      expect(ApiCommandAccess.values.map((e) => e.name), [
        'public',
        'user',
        'entity',
        'appAdmin',
      ]);
    });
  });
}

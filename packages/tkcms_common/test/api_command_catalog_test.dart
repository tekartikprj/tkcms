import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/src/flavor/flavor.dart';
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_server.dart';

class _Query extends ApiQuery {
  final zeta = CvField<String>('zeta');
  final alpha = CvField<int>('alpha');

  @override
  CvFields get fields => [zeta, alpha];
}

class _Provider implements ApiCommandCatalogProvider {
  @override
  final List<ApiCommandDef> commandDefs;

  _Provider(this.commandDefs);
}

/// A server whose declarations grow after its construction.
class _GrowingServer extends TkCmsServerAppV2 {
  _GrowingServer({required super.context}) : super(apiVersion: apiVersion2);

  final extraDefs = <ApiCommandDef>[];

  @override
  List<ApiCommandDef> get commandDefs => [...super.commandDefs, ...extraDefs];
}

/// A server whose declarations throw (a broken declaration).
class _ThrowingDefsServer extends TkCmsServerAppV2 {
  _ThrowingDefsServer({required super.context})
    : super(apiVersion: apiVersion2);

  @override
  List<ApiCommandDef> get commandDefs => throw StateError('broken declaration');
}

List<ApiCommandDef> _defsOutOfOrder() => [
  ApiCommandDef(name: 'b', description: 'B.'),
  ApiCommandDef(name: 'a', description: 'A other.', app: 'other-app'),
  ApiCommandDef(
    name: 'a',
    description: 'A mine.',
    app: 'my-app',
    access: ApiCommandAccess.user,
    readOnly: true,
    newQuery: _Query.new,
  ),
  ApiCommandDef(name: 'a', description: 'A any.', aliasOf: 'b'),
];

/// Fails when a map of [value], at any level, has its keys out of order.
void _expectSortedKeys(Object? value, [String path = '']) {
  if (value is Map) {
    var keys = value.keys.cast<String>().toList();
    expect(keys, [...keys]..sort(), reason: 'keys of $path');
    value.forEach((key, child) => _expectSortedKeys(child, '$path/$key'));
  } else if (value is List) {
    for (var i = 0; i < value.length; i++) {
      _expectSortedKeys(value[i], '$path[$i]');
    }
  }
}

Future<TkCmsServerAppContext> _memoryContext() async {
  var ffServicesContext = await initFirebaseServicesMemory();
  var ffServerContext = await ffServicesContext.initServer();
  addTearDown(ffServerContext.close);
  return TkCmsServerAppContext(
    firebaseContext: ffServerContext,
    flavorContext: FlavorContext.test,
  );
}

void main() {
  group('api_command_catalog', () {
    test('catalog sorted and stable', () {
      var provider = _Provider(_defsOutOfOrder());
      var catalog = tkCmsApiCommandCatalog(provider);
      expect(catalog['version'], 1);
      var commands = (catalog['commands'] as List).cast<Map>();
      expect(
        commands.map((command) => '${command['name']} ${command['app']}'),
        ['a null', 'a my-app', 'a other-app', 'b null'],
      );
      expect(commands[0]['aliasOf'], 'b');
      expect(commands[1].keys, [
        'access',
        'app',
        'description',
        'inputSchema',
        'name',
        'readOnly',
      ]);
      expect(commands[1]['inputSchema'], {
        'properties': {
          'alpha': {'type': 'integer'},
          'zeta': {'type': 'string'},
        },
        'type': 'object',
      });
      _expectSortedKeys(catalog);
      var text = jsonEncode(catalog);
      expect(text, startsWith('{"commands":[{"access":"public",'));

      var hash = tkCmsApiCommandCatalogHash(catalog);
      expect(hash, matches(RegExp(r'^[0-9a-f]{12}$')));
      expect(
        hash,
        sha256.convert(utf8.encode(text)).toString().substring(0, 12),
      );
      expect(
        tkCmsApiCommandCatalogHash(tkCmsApiCommandCatalog(provider)),
        hash,
      );
      var reversed = _Provider(_defsOutOfOrder().reversed.toList());
      expect(tkCmsApiCommandCatalog(reversed), catalog);
      expect(
        tkCmsApiCommandCatalogHash(tkCmsApiCommandCatalog(reversed)),
        hash,
      );
      // A json round trip (a shipped catalog) hashes the same.
      expect(
        tkCmsApiCommandCatalogHash(jsonDecode(text) as Map<String, Object?>),
        hash,
      );
      // Another declaration, another hash.
      var other = _Provider([
        ..._defsOutOfOrder(),
        ApiCommandDef(name: 'c', description: 'C.'),
      ]);
      expect(
        tkCmsApiCommandCatalogHash(tkCmsApiCommandCatalog(other)),
        isNot(hash),
      );
    });
    test('catalog of the base server', () async {
      var server = TkCmsServerAppV2(
        context: await _memoryContext(),
        apiVersion: apiVersion2,
      );
      var catalog = tkCmsApiCommandCatalog(server);
      var commands = (catalog['commands'] as List).cast<Map>();
      expect(
        {
          for (var command in commands)
            command['name']: '${command['access']} ${command['readOnly']}',
        },
        {
          'auth/me': 'public true',
          'cron': 'public true',
          'echo': 'public true',
          'info': 'public true',
          'secured': 'public false',
          'timestamp': 'public true',
        },
      );
      expect(
        TkCmsServerAppV2.baseCommandDefs.map((def) => def.name),
        server.commandDefs.map((def) => def.name),
      );
      expect(server.catalogHash, tkCmsApiCommandCatalogHash(catalog));
      // The same on every build (vm, node...): a change of a base
      // declaration (or of the schema of its models) updates this hash.
      expect(server.catalogHash, '429019dda3eb');
    });
    test('catalogHash follows the declarations added later', () async {
      var server = _GrowingServer(context: await _memoryContext());
      var hash = server.catalogHash;
      expect(server.catalogHash, hash);
      server.extraDefs.add(ApiCommandDef(name: 'later', description: 'L.'));
      expect(server.catalogHash, isNot(hash));
    });
    test('info answers without catalog when a declaration throws', () async {
      var server = _ThrowingDefsServer(context: await _memoryContext());
      // The catalog itself keeps the throw visible.
      expect(() => server.catalogHash, throwsStateError);
      var printed = <String>[];
      var result = await runZoned(
        () => server.onGetInfoCommand(ApiRequest(command: commandInfo)),
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => printed.add(line),
        ),
      );
      expect(result, isA<ApiGetInfoResult>());
      result as ApiGetInfoResult;
      expect(result.catalog.v, isNull);
      expect(result.toMap().containsKey('catalog'), isFalse);
      expect(result.projectId.v, isNotNull);
      // The failure is logged.
      expect(printed, [contains('broken declaration')]);
    });
  });
}

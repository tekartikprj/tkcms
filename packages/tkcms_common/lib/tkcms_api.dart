// ignore_for_file: depend_on_referenced_packages

/// The tkcms api: the request envelope and its models ([ApiRequest],
/// [ApiQuery], [ApiResult], [ApiError], [ApiException]), the client
/// [TkCmsApiServiceBaseV2] (callable or https), the secured options and the
/// server aligned clock [TkCmsTimestampService].
///
/// Call [initApiBuilders] (the service bases do) and register your own
/// models with `cvAddConstructors` before decoding.
library;

export 'package:cv/cv_json.dart';
export 'package:tekartik_http/http_client.dart';

export 'src/api/api_command.dart'
    show
        apiCommandSecured,
        apiCommandEcho,
        apiCommandEchoSecuredOptionsV2,
        apiCommandEchoSecuredOptions,
        apiCommandEchoSecuredOptionsV1,
        apiCommandEchoSecured,
        apiCommandAuthMe;
export 'src/api/api_command_catalog.dart'
    show
        tkCmsApiCommandCatalogVersion,
        tkCmsApiCommandCatalog,
        tkCmsApiCommandCatalogHash;
export 'src/api/api_command_def.dart'
    show
        ApiCommandAccess,
        ApiCommandDef,
        ApiCommandCatalogProvider,
        tkCmsCvModelJsonSchema;
export 'src/api/api_exception.dart';
export 'src/api/api_handler.dart' show FestenaoApiHandler;
export 'src/api/api_service_base_v1.dart';
export 'src/api/api_service_base_v2.dart';
export 'src/api/api_service_common.dart';
export 'src/api/model/api_models.dart';
export 'src/api/model/api_secured.dart'
    show
        ApiSecuredEncOptions,
        apiSecuredEncOptionsVersion1,
        apiSecuredEncOptionsVersion2,
        TekartikModelSecuredExt,
        TekartikApiQuerySecuredExt,
        TekartikApiQuerySecuredRequestExt,
        ApiSecuredQuery,
        ApiSecuredEncOptionsExt;
export 'src/time/timestamp_service.dart'
    show TkCmsTimestampProvider, TkCmsTimestampService;

import 'package:tkcms_common/tkcms_server.dart';

import 'job_api.dart';
import 'job_exception.dart';
import 'job_service.dart';

/// A server answering the job commands ([apiCommandJobGet],
/// [apiCommandJobFileGet], [apiCommandJobCancel]) from its [jobService]:
/// its `onCommand` tries [onJobCommand] first.
///
/// The job id is the only key: a job has no owner and these commands check
/// no caller, whoever holds the id (random, told to the creator of the job
/// only) reads the job and its files, input ones included, and cancels it.
/// An app whose files are private adds its own check before calling
/// [onJobCommand]: the signed in user, against an owner it keeps with the
/// job (in its `input` for instance).
///
/// The commands are not declared in the command catalog of the server.
mixin TkCmsJobServerAppMixin on TkCmsServerAppV2 {
  /// The jobs of the server.
  TkCmsJobService get jobService;

  /// Answers a job command, null for any other command. A
  /// [TkCmsJobException] becomes an [ApiException] (see
  /// [apiExceptionFromJobException]), any other error is thrown as is.
  Future<ApiResult?> onJobCommand(ApiRequest apiRequest) async {
    try {
      switch (apiRequest.command.v) {
        case apiCommandJobGet:
          initTkCmsJobApiBuilders();
          final query = apiRequest.query<ApiJobQuery>();
          return apiJobResultFromInfo(
            await jobService.get(query.jobId.v ?? ''),
          );
        case apiCommandJobCancel:
          initTkCmsJobApiBuilders();
          final query = apiRequest.query<ApiJobQuery>();
          return apiJobResultFromInfo(
            await jobService.cancel(query.jobId.v ?? ''),
          );
        case apiCommandJobFileGet:
          initTkCmsJobApiBuilders();
          final query = apiRequest.query<ApiJobFileQuery>();
          final file = await jobService.readFile(
            query.jobId.v ?? '',
            query.name.v ?? '',
          );
          return ApiJobFileResult()
            ..mimeType.v = file.mimeType
            ..content.v = apiJobFileContent(file.bytes);
        default:
          return null;
      }
    } on TkCmsJobException catch (e) {
      throw apiExceptionFromJobException(e);
    }
  }
}
